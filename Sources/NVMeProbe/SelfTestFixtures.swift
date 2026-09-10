import Foundation
import NVMeCore
import SQLite3

// MARK: - Legacy schema fixtures

extension SelfTest {
    static func createV1Fixture(at url: URL) throws {
        try execFixtureSQL(
            """
            CREATE TABLE schema_info (version INTEGER NOT NULL);
            INSERT INTO schema_info(version) VALUES (1);
            CREATE TABLE device (
                id INTEGER PRIMARY KEY,
                serial TEXT NOT NULL UNIQUE,
                model TEXT NOT NULL,
                firmware TEXT NOT NULL,
                capacity_bytes INTEGER NOT NULL,
                bsd_name TEXT NOT NULL,
                first_seen_at INTEGER NOT NULL,
                last_seen_at INTEGER NOT NULL
            );
            CREATE TABLE sample (
                device_id INTEGER NOT NULL REFERENCES device(id) ON DELETE CASCADE,
                ts INTEGER NOT NULL,
                critical_warning INTEGER NOT NULL,
                temperature_kelvin INTEGER NOT NULL,
                available_spare INTEGER NOT NULL,
                available_spare_threshold INTEGER NOT NULL,
                percentage_used INTEGER NOT NULL,
                data_units_read INTEGER NOT NULL,
                data_units_written INTEGER NOT NULL,
                host_read_commands INTEGER NOT NULL,
                host_write_commands INTEGER NOT NULL,
                controller_busy_time INTEGER NOT NULL,
                power_cycles INTEGER NOT NULL,
                power_on_hours INTEGER NOT NULL,
                unsafe_shutdowns INTEGER NOT NULL,
                media_errors INTEGER NOT NULL,
                error_log_entries INTEGER NOT NULL,
                PRIMARY KEY (device_id, ts)
            ) WITHOUT ROWID;
            CREATE INDEX sample_ts ON sample(ts);
            INSERT INTO device VALUES
                (7, 'LEGACY-7', 'Legacy Seven', '1', 7, 'disk7', 100, 100),
                (11, 'LEGACY-11', 'Legacy Eleven', '1', 11, 'disk11', 200, 200);
            INSERT INTO sample VALUES
                (7, 100, 0, 300, 100, 10, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11),
                (11, 200, 0, 301, 100, 10, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11);
            """,
            at: url,
            label: "v1"
        )
    }

    /// The exact shape the shipped v1→v2 migration produced: `device` already
    /// carries `storage_key`, but `sample` still names the temporary parent.
    static func createBrokenV2Fixture(at url: URL) throws {
        try execFixtureSQL(
            """
            PRAGMA foreign_keys=OFF;
            CREATE TABLE schema_info (version INTEGER NOT NULL);
            INSERT INTO schema_info(version) VALUES (2);
            CREATE TABLE device (
                id INTEGER PRIMARY KEY,
                storage_key TEXT NOT NULL UNIQUE,
                serial TEXT,
                model TEXT NOT NULL,
                firmware TEXT NOT NULL,
                capacity_bytes INTEGER NOT NULL,
                bsd_name TEXT NOT NULL,
                first_seen_at INTEGER NOT NULL,
                last_seen_at INTEGER NOT NULL
            );
            CREATE TABLE sample (
                device_id INTEGER NOT NULL REFERENCES device_v2(id) ON DELETE CASCADE,
                ts INTEGER NOT NULL,
                critical_warning INTEGER NOT NULL,
                temperature_kelvin INTEGER NOT NULL,
                available_spare INTEGER NOT NULL,
                available_spare_threshold INTEGER NOT NULL,
                percentage_used INTEGER NOT NULL,
                data_units_read INTEGER NOT NULL,
                data_units_written INTEGER NOT NULL,
                host_read_commands INTEGER NOT NULL,
                host_write_commands INTEGER NOT NULL,
                controller_busy_time INTEGER NOT NULL,
                power_cycles INTEGER NOT NULL,
                power_on_hours INTEGER NOT NULL,
                unsafe_shutdowns INTEGER NOT NULL,
                media_errors INTEGER NOT NULL,
                error_log_entries INTEGER NOT NULL,
                PRIMARY KEY (device_id, ts)
            ) WITHOUT ROWID;
            CREATE INDEX sample_ts ON sample(ts);
            INSERT INTO device VALUES
                (3, 'serial:BROKEN-3', 'BROKEN-3', 'Broken Three', '1', 3, 'disk3', 100, 100);
            INSERT INTO sample VALUES
                (3, 100, 0, 300, 100, 10, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11);
            """,
            at: url,
            label: "v2"
        )
    }

    /// Opens `url`, runs `sql` as a single batch, and closes the connection.
    /// Shared by the legacy-schema fixtures above.
    private static func execFixtureSQL(_ sql: String, at url: URL, label: String) throws {
        var database: OpaquePointer?
        let open = sqlite3_open(url.path, &database)
        guard open == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw ProbeError.failed("cannot create \(label) fixture (SQLite \(open))")
        }
        defer { sqlite3_close(database) }

        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
        guard result == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? "SQLite \(result)"
            sqlite3_free(errorMessage)
            throw ProbeError.failed("cannot create \(label) fixture: \(message)")
        }
        sqlite3_free(errorMessage)
    }

    static func checkSaturation() throws {
        try expect(saturatingInt64(UInt128.max) == Int64.max, "UInt128.max did not clamp to Int64.max")
        try expect(saturatingInt64(UInt128(53_164_994)) == 53_164_994, "small value was altered")
        try expect(saturatingInt64(UInt128(Int64.max)) == Int64.max, "Int64.max boundary altered")
    }

    static func checkSeedArguments(_ root: URL) async throws {
        let output = root.appending(path: "seed.sqlite")
        let parsed = try Probe.parseSeedArguments([
            "--output", output.path, "--days", "1", "--interval-minutes", "60"
        ])
        try expect(
            parsed.url == output && parsed.days == 1 && parsed.intervalMinutes == 60,
            "seed parser changed valid arguments"
        )
        try expect(
            try Seeder.sampleCount(days: 1, intervalMinutes: 60) == 24,
            "seed sample count is not one per hour"
        )

        for arguments in [
            [String](),
            ["--output", output.path, "--days", "0"],
            ["--output", output.path, "--interval-minutes", "-1"],
            ["--output", output.path, "--days", String(Int.max)],
            ["--output", output.path, "--days", "1000", "--interval-minutes", "1"],
            ["--output", output.path, "--output", root.appending(path: "second.sqlite").path]
        ] {
            do {
                _ = try Probe.parseSeedArguments(arguments)
                throw ProbeError.failed("seed parser accepted \(arguments)")
            } catch let error as ProbeError {
                guard case .usage = error else { throw error }
            }
        }

        let sentinel = Data("existing seed output".utf8)
        try sentinel.write(to: output)
        do {
            _ = try Probe.parseSeedArguments(["--output", output.path])
            throw ProbeError.failed("seed parser accepted an existing output")
        } catch let error as ProbeError {
            guard case .usage = error else { throw error }
        }
        try expect(try Data(contentsOf: output) == sentinel, "seed parser changed existing output")
    }
}
