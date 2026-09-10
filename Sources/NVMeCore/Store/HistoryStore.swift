import Foundation
import SQLite3

public struct HistoryWindow: Sendable {
    public let rows: [SampleRow]
    public let baseline: SampleRow?
    public let latest: SampleRow?
    public let sampleCount: Int
}

public struct HistoryCounts: Sendable {
    public let devices: Int
    public let samples: Int
    public let firstTS: Int?
    public let lastTS: Int?
}

/// Owns the SQLite connection; every read and write is serialised here.
public actor HistoryStore {
    let db: SQLiteConnection
    /// Immutable, so it is safe to read from any actor.
    public nonisolated let url: URL

    /// `$NVME_MONITOR_DB` overrides the location (used by the probe CLI and by
    /// verification runs); otherwise the app's Application Support directory.
    public static func defaultURL() -> URL {
        if let override = ProcessInfo.processInfo.environment["NVME_MONITOR_DB"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return base.appending(path: "NVMeMonitor/history.sqlite")
    }

    public init(url: URL = HistoryStore.defaultURL()) throws {
        self.url = url
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        db = try SQLiteConnection(path: url.path)
        try Schema.migrate(db)
    }

    // MARK: - Devices

    public func upsertDevice(_ device: NVMeDevice, now: Date = Date()) throws -> Int64 {
        let ts = SampleRow.timestamp(at: now)
        let stmt = try db.prepare(
            """
            INSERT INTO device(
                storage_key, serial, model, firmware, capacity_bytes, bsd_name,
                first_seen_at, last_seen_at
            )
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?7)
            ON CONFLICT(storage_key) DO UPDATE SET
                serial = excluded.serial,
                model = excluded.model,
                firmware = excluded.firmware,
                capacity_bytes = excluded.capacity_bytes,
                bsd_name = excluded.bsd_name,
                last_seen_at = excluded.last_seen_at
            RETURNING id
            """
        )
        try stmt.bind(1, device.storageKey)
        try stmt.bind(2, device.serial)
        try stmt.bind(3, device.model)
        try stmt.bind(4, device.firmware)
        try stmt.bind(5, device.capacityBytes)
        try stmt.bind(6, device.bsdName)
        try stmt.bind(7, ts)
        guard try stmt.step() else { throw StoreError.deviceNotFound(device.storageKey) }
        return stmt.int64(0)
    }

    public func devices() throws -> [StoredDevice] {
        let stmt = try db.prepare(
            """
            SELECT
                id, storage_key, serial, model, firmware, capacity_bytes,
                bsd_name, first_seen_at, last_seen_at
            FROM device ORDER BY bsd_name, storage_key
            """
        )
        var result: [StoredDevice] = []
        while try stmt.step() {
            result.append(
                StoredDevice(
                    id: stmt.int64(0),
                    device: NVMeDevice(
                        bsdName: stmt.string(6),
                        model: stmt.string(3),
                        serial: stmt.isNull(2) ? nil : stmt.string(2),
                        storageKey: stmt.string(1),
                        firmware: stmt.string(4),
                        capacityBytes: stmt.int64(5)
                    ),
                    firstSeen: Date(timeIntervalSince1970: Double(stmt.int64(7))),
                    lastSeen: Date(timeIntervalSince1970: Double(stmt.int64(8)))
                )
            )
        }
        return result
    }

    // MARK: - Samples

    public func insert(_ snapshot: SMARTSnapshot, deviceID: Int64, replace: Bool = false) throws {
        try insert(row: SampleRow(snapshot: snapshot), deviceID: deviceID, replace: replace)
    }

    public func insert(row: SampleRow, deviceID: Int64, replace: Bool = false) throws {
        let stmt = try db.prepare(Self.insertSQL(replace: replace))
        try bind(row: row, deviceID: deviceID, into: stmt)
        try stmt.run()
    }

    /// Bulk insert used by the CSV import and the seeder; one statement, one transaction.
    public func insert(rows: [SampleRow], deviceID: Int64, replace: Bool = false) throws -> Int {
        guard !rows.isEmpty else { return 0 }
        return try db.transaction { try bulkInsert(rows: rows, deviceID: deviceID, replace: replace) }
    }

    /// Same as above without opening a transaction, for callers that already own one.
    func bulkInsert(rows: [SampleRow], deviceID: Int64, replace: Bool) throws -> Int {
        guard !rows.isEmpty else { return 0 }
        let stmt = try db.prepare(Self.insertSQL(replace: replace))
        let before = db.totalChanges
        for row in rows {
            try bind(row: row, deviceID: deviceID, into: stmt)
            try stmt.run()
            try stmt.reset()
        }
        return Int(db.totalChanges - before)
    }

    public func lastSampleTimestamp(deviceID: Int64) throws -> Int? {
        let stmt = try db.prepare("SELECT MAX(ts) FROM sample WHERE device_id = ?1")
        try stmt.bind(1, deviceID)
        guard try stmt.step(), !stmt.isNull(0) else { return nil }
        return stmt.int(0)
    }

    public func latestSample(deviceID: Int64) throws -> SampleRow? {
        let stmt = try db.prepare(
            "SELECT ts, \(Schema.sampleColumnList) FROM sample "
                + "WHERE device_id = ?1 ORDER BY ts DESC LIMIT 1"
        )
        try stmt.bind(1, deviceID)
        guard try stmt.step() else { return nil }
        return Self.row(from: stmt)
    }

    public func rows(deviceID: Int64, from: Int, to: Int) throws -> [SampleRow] {
        let stmt = try db.prepare(
            "SELECT ts, \(Schema.sampleColumnList) FROM sample "
                + "WHERE device_id = ?1 AND ts >= ?2 AND ts <= ?3 ORDER BY ts"
        )
        try stmt.bind(1, deviceID)
        try stmt.bind(2, from)
        try stmt.bind(3, to)
        var result: [SampleRow] = []
        while try stmt.step() { result.append(Self.row(from: stmt)) }
        return result
    }

    /// Newest sample strictly before `before`, so the first in-range bucket can
    /// account for writes that happened since the previous sample.
    public func baselineRow(deviceID: Int64, before: Int) throws -> SampleRow? {
        let stmt = try db.prepare(
            "SELECT ts, \(Schema.sampleColumnList) FROM sample "
                + "WHERE device_id = ?1 AND ts < ?2 ORDER BY ts DESC LIMIT 1"
        )
        try stmt.bind(1, deviceID)
        try stmt.bind(2, before)
        guard try stmt.step() else { return nil }
        return Self.row(from: stmt)
    }

    public func counts() throws -> HistoryCounts {
        let stmt = try db.prepare(
            """
            SELECT (SELECT COUNT(*) FROM device), (SELECT COUNT(*) FROM sample),
                   (SELECT MIN(ts) FROM sample), (SELECT MAX(ts) FROM sample)
            """
        )
        guard try stmt.step() else { return HistoryCounts(devices: 0, samples: 0, firstTS: nil, lastTS: nil) }
        return HistoryCounts(
            devices: stmt.int(0),
            samples: stmt.int(1),
            firstTS: stmt.optionalInt(2),
            lastTS: stmt.optionalInt(3)
        )
    }

    public func sampleCount(deviceID: Int64) throws -> Int {
        let stmt = try db.prepare("SELECT COUNT(*) FROM sample WHERE device_id = ?1")
        try stmt.bind(1, deviceID)
        return try stmt.step() ? stmt.int(0) : 0
    }

    public func historyWindow(deviceID: Int64, from: Int, to: Int) throws -> HistoryWindow {
        try db.readTransaction {
            let loadedRows = try rows(deviceID: deviceID, from: from, to: to)
            let loadedBaseline = try baselineRow(deviceID: deviceID, before: from)
            let loadedLatest: SampleRow?
            if let last = loadedRows.last {
                loadedLatest = last
            } else {
                loadedLatest = try latestSample(deviceID: deviceID)
            }
            let count = try sampleCount(deviceID: deviceID)
            return HistoryWindow(
                rows: loadedRows,
                baseline: loadedBaseline,
                latest: loadedLatest,
                sampleCount: count
            )
        }
    }

    // MARK: - Statement helpers

    private static func insertSQL(replace: Bool) -> String {
        let columns = (["device_id", "ts"] + Schema.sampleColumns).joined(separator: ", ")
        let placeholders = (1...(Schema.sampleColumns.count + 2)).map { "?\($0)" }.joined(separator: ", ")
        return "INSERT OR \(replace ? "REPLACE" : "IGNORE") INTO sample(\(columns)) VALUES (\(placeholders))"
    }

    private func bind(row: SampleRow, deviceID: Int64, into stmt: Statement) throws {
        try stmt.bind(1, deviceID)
        try stmt.bind(2, row.ts)
        for (offset, value) in row.values.enumerated() {
            try stmt.bind(Int32(offset + 3), value)
        }
    }

    private static func row(from stmt: Statement) -> SampleRow {
        let values = (0..<Schema.sampleColumns.count).map { stmt.int64(Int32($0 + 1)) }
        return SampleRow(ts: stmt.int(0), values: values)
    }
}
