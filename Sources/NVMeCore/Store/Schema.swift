import Foundation

enum Schema {
    static let currentVersion = 3

    static let pragmas = """
        PRAGMA journal_mode=WAL;
        PRAGMA foreign_keys=ON;
        PRAGMA busy_timeout=5000;
        """

    /// The `device` table shape. `tables` and the v1→v2 rebuild both build from
    /// here so a migrated table cannot differ from a freshly created one.
    static func deviceDDL(table: String, ifNotExists: Bool) -> String {
        """
        CREATE TABLE \(ifNotExists ? "IF NOT EXISTS " : "")\(table) (
            id             INTEGER PRIMARY KEY,
            storage_key    TEXT    NOT NULL UNIQUE,
            serial         TEXT,
            model          TEXT    NOT NULL,
            firmware       TEXT    NOT NULL,
            capacity_bytes INTEGER NOT NULL,
            bsd_name       TEXT    NOT NULL,
            first_seen_at  INTEGER NOT NULL,
            last_seen_at   INTEGER NOT NULL
        );
        """
    }

    /// The `sample` table shape. `REFERENCES device(id)` always names the final
    /// parent, even while the new table is created under a temporary name:
    /// `ALTER TABLE ... RENAME` only rewrites REFERENCES clauses while
    /// foreign_keys is ON, and the rebuilds run with it OFF. A temporary parent
    /// name here survives the rename and makes every later write fail with
    /// "no such table: main.<temp>".
    static func sampleDDL(table: String, ifNotExists: Bool) -> String {
        """
        CREATE TABLE \(ifNotExists ? "IF NOT EXISTS " : "")\(table) (
            device_id                 INTEGER NOT NULL REFERENCES device(id) ON DELETE CASCADE,
            ts                        INTEGER NOT NULL,
            critical_warning          INTEGER NOT NULL,
            temperature_kelvin        INTEGER NOT NULL,
            available_spare           INTEGER NOT NULL,
            available_spare_threshold INTEGER NOT NULL,
            percentage_used           INTEGER NOT NULL,
            data_units_read           INTEGER NOT NULL,
            data_units_written        INTEGER NOT NULL,
            host_read_commands        INTEGER NOT NULL,
            host_write_commands       INTEGER NOT NULL,
            controller_busy_time      INTEGER NOT NULL,
            power_cycles              INTEGER NOT NULL,
            power_on_hours            INTEGER NOT NULL,
            unsafe_shutdowns          INTEGER NOT NULL,
            media_errors              INTEGER NOT NULL,
            error_log_entries         INTEGER NOT NULL,
            PRIMARY KEY (device_id, ts)
        ) WITHOUT ROWID;
        """
    }

    static let tables = """
        CREATE TABLE IF NOT EXISTS schema_info (version INTEGER NOT NULL);
        \(deviceDDL(table: "device", ifNotExists: true))
        \(sampleDDL(table: "sample", ifNotExists: true))
        CREATE INDEX IF NOT EXISTS sample_ts ON sample(ts);
        """

    /// Storage order of the sample counters — the single definition of the
    /// sample layout, shared by every INSERT/SELECT so the read and write
    /// paths cannot drift apart. `SelfTest.checkSampleLayout` pins it end to
    /// end against the `sample` DDL above.
    static let sampleFields: [SMARTAttribute] = [
        .criticalWarning, .temperature, .availableSpare, .availableSpareThreshold,
        .percentageUsed, .dataUnitsRead, .dataUnitsWritten, .hostReadCommands,
        .hostWriteCommands, .controllerBusyTime, .powerCycles, .powerOnHours,
        .unsafeShutdowns, .mediaErrors, .errorLogEntries
    ]

    static let sampleColumns = sampleFields.map(\.column)

    /// "critical_warning, temperature_kelvin, …" — every sample SELECT
    /// interpolates this, so it is joined once rather than per query.
    static let sampleColumnList = sampleColumns.joined(separator: ", ")

    /// The same list aliased to `s`, for the transfer joins.
    static let prefixedSampleColumnList = sampleColumns.map { "s.\($0)" }.joined(separator: ", ")

    static func migrate(_ db: SQLiteConnection) throws {
        try db.exec(pragmas)

        guard let found = try storedVersion(db) else {
            try createCurrentSchema(db)
            return
        }
        guard found <= currentVersion else {
            throw StoreError.unsupportedSchema(found: found, supported: currentVersion)
        }
        if found < currentVersion {
            // The rebuilds drop and rename parent tables, so enforcement is off
            // for the whole chain and restored before the top-up below.
            try db.exec("PRAGMA foreign_keys=OFF")
            defer { try? db.exec("PRAGMA foreign_keys=ON") }
            var version = found
            while version < currentVersion {
                switch version {
                case 1: try migrateV1ToV2(db)
                case 2: try migrateV2ToV3(db)
                default:
                    throw StoreError.unsupportedSchema(found: version, supported: currentVersion)
                }
                version += 1
            }
        }
        try db.transaction { try db.exec(tables) }
    }

    private static func storedVersion(_ db: SQLiteConnection) throws -> Int? {
        let schemaExists = try db.prepare(
            "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'schema_info'"
        )
        guard try schemaExists.step() else { return nil }
        let versionQuery = try db.prepare("SELECT version FROM schema_info LIMIT 1")
        return try versionQuery.step() ? versionQuery.int(0) : nil
    }

    private static func createCurrentSchema(_ db: SQLiteConnection) throws {
        try db.transaction {
            try db.exec(tables)
            let insert = try db.prepare("INSERT INTO schema_info(version) VALUES (?1)")
            try insert.bind(1, currentVersion)
            try insert.run()
        }
    }

    private static func migrateV1ToV2(_ db: SQLiteConnection) throws {
        try db.transaction {
            try db.exec(
                """
                DROP INDEX IF EXISTS sample_ts;
                \(deviceDDL(table: "device_v2", ifNotExists: false))
                INSERT INTO device_v2(
                    id, storage_key, serial, model, firmware, capacity_bytes,
                    bsd_name, first_seen_at, last_seen_at
                )
                SELECT
                    id, 'serial:' || serial, serial, model, firmware, capacity_bytes,
                    bsd_name, first_seen_at, last_seen_at
                FROM device;

                \(sampleDDL(table: "sample_v2", ifNotExists: false))
                INSERT INTO sample_v2(device_id, ts, \(sampleColumnList))
                SELECT device_id, ts, \(sampleColumnList) FROM sample;

                DROP TABLE sample;
                DROP TABLE device;
                ALTER TABLE device_v2 RENAME TO device;
                ALTER TABLE sample_v2 RENAME TO sample;
                CREATE INDEX sample_ts ON sample(ts);
                UPDATE schema_info SET version = 2;
                """
            )
        }
    }

    /// Every v2 database produced by the v1→v2 migration carries
    /// `REFERENCES device_v2(id)` in `sample`: the rename left the temporary
    /// parent name behind because foreign_keys was OFF, so reads worked while
    /// every sample INSERT failed with "no such table: main.device_v2".
    /// `sample` is rebuilt unconditionally — a v2 `sample` that is already
    /// correct (created by `tables` on a fresh install) is copied unchanged,
    /// which is cheaper and far more predictable than sniffing
    /// `pragma_foreign_key_list` to decide.
    private static func migrateV2ToV3(_ db: SQLiteConnection) throws {
        try db.transaction {
            try db.exec(
                """
                DROP INDEX IF EXISTS sample_ts;
                \(sampleDDL(table: "sample_v3", ifNotExists: false))
                INSERT INTO sample_v3(device_id, ts, \(sampleColumnList))
                SELECT device_id, ts, \(sampleColumnList) FROM sample;
                DROP TABLE sample;
                ALTER TABLE sample_v3 RENAME TO sample;
                CREATE INDEX sample_ts ON sample(ts);
                UPDATE schema_info SET version = 3;
                """
            )
        }
    }
}
