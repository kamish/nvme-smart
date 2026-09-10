import Foundation
import Darwin
import SQLite3

public struct ImportResult: Sendable {
    public let insertedSamples: Int
    public let insertedDevices: Int
}

/// ISO-8601 UTC timestamps are the interchange format for CSV exports.
/// `ISO8601FormatStyle` is a Sendable value type, unlike `ISO8601DateFormatter`.
public enum Transfer {
    private static let style = Date.ISO8601FormatStyle(timeZone: .gmt)

    public static func iso(_ date: Date) -> String { style.format(date) }
    public static func date(from text: String) -> Date? { try? style.parse(text) }
}

extension HistoryStore {
    static let csvColumns = ["device_key", "serial", "model", "timestamp"] + Schema.sampleColumns

    // MARK: - Export

    /// Writes a standalone copy of the history database.
    ///
    /// The copy is switched to journal_mode=DELETE before closing, so the
    /// exported file is a single portable file with no -wal/-shm sidecars.
    public func exportDatabase(to url: URL) throws {
        try withExportDestination(to: url) { payload in
            let destination = try SQLiteConnection(path: payload.path)
            defer { destination.close() }
            try db.backup(to: destination)
            try destination.exec("PRAGMA journal_mode=DELETE")
            destination.close()
        }
    }

    public func exportCSV(to url: URL) throws {
        try withExportDestination(to: url) { payload in
            try writeCSV(to: payload)
        }
    }

    /// Writes to a sibling staging directory, then atomically replaces the
    /// destination only after a complete, synced payload exists.
    func withExportDestination(to url: URL, _ body: (URL) throws -> Void) throws {
        try validateExportDestination(url)

        let fileManager = FileManager.default
        let staging = url.deletingLastPathComponent()
            .appending(path: ".nvme-export-\(UUID().uuidString)")
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: staging) }

        let payload = staging.appending(path: "payload")
        try body(payload)

        let handle = try FileHandle(forUpdating: payload)
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        try validateExportDestination(url)
        guard Darwin.rename(payload.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func writeCSV(to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: Data()) else {
            throw TransferError.notReadable(url.path)
        }
        let handle = try FileHandle(forWritingTo: url)
        var didClose = false
        defer {
            if !didClose { try? handle.close() }
        }

        var buffer = Self.csvColumns.joined(separator: ",") + "\n"
        let stmt = try db.prepare(
            """
            SELECT d.storage_key, d.serial, d.model, s.ts, \(Schema.prefixedSampleColumnList)
            FROM sample s JOIN device d ON d.id = s.device_id
            ORDER BY d.storage_key, s.ts
            """
        )
        let columnCount = Int32(Schema.sampleColumns.count)
        while try stmt.step() {
            buffer += csvQuote(stmt.string(0))
            buffer += "," + csvQuote(stmt.isNull(1) ? "" : stmt.string(1))
            buffer += "," + csvQuote(stmt.string(2))
            buffer += "," + Transfer.iso(Date(timeIntervalSince1970: Double(stmt.int64(3))))
            for index in 0..<columnCount {
                buffer += ",\(stmt.int64(index + 4))"
            }
            buffer += "\n"
            if buffer.utf8.count > 1 << 16 {
                try handle.write(contentsOf: Data(buffer.utf8))
                buffer.removeAll(keepingCapacity: true)
            }
        }
        if !buffer.isEmpty { try handle.write(contentsOf: Data(buffer.utf8)) }
        try handle.synchronize()
        try handle.close()
        didClose = true
    }

    private func validateExportDestination(_ destination: URL) throws {
        let fileManager = FileManager.default
        let sourceMembers = ["", "-wal", "-shm", "-journal"].map {
            URL(fileURLWithPath: url.path + $0)
        }
        for source in sourceMembers {
            if canonicalURL(destination) == canonicalURL(source) {
                throw TransferError.unsafeDestination(destination.path)
            }
            if try sameFile(destination, source) {
                throw TransferError.unsafeDestination(destination.path)
            }
        }

        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory), isDirectory.boolValue {
            throw TransferError.unsafeDestination(destination.path)
        }
        for suffix in ["-wal", "-shm", "-journal"] {
            let sidecar = URL(fileURLWithPath: destination.path + suffix)
            if fileManager.fileExists(atPath: sidecar.path) {
                throw TransferError.unsafeDestination(destination.path)
            }
        }
    }

    private func canonicalURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func sameFile(_ lhs: URL, _ rhs: URL) throws -> Bool {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: lhs.path), fileManager.fileExists(atPath: rhs.path) else {
            return false
        }
        let left = try fileManager.attributesOfItem(atPath: lhs.path)
        let right = try fileManager.attributesOfItem(atPath: rhs.path)
        guard
            let leftDevice = left[.systemNumber] as? NSNumber,
            let leftInode = left[.systemFileNumber] as? NSNumber,
            let rightDevice = right[.systemNumber] as? NSNumber,
            let rightInode = right[.systemFileNumber] as? NSNumber
        else {
            return false
        }
        return leftDevice == rightDevice && leftInode == rightInode
    }

    // MARK: - Import

    public func importFile(_ url: URL) throws -> ImportResult {
        switch url.pathExtension.lowercased() {
        case "csv": return try importCSV(url)
        case "sqlite", "db", "sqlite3": return try importDatabase(url)
        case let other: throw TransferError.unsupportedFormat(other)
        }
    }

    /// Merges another history database. Existing (device, ts) rows are kept.
    ///
    /// The source is copied to a temporary file first: the user's file is never
    /// written to, and a stale -wal beside it cannot block the read.
    private func importDatabase(_ url: URL) throws -> ImportResult {
        try withImportCopy(of: url) { temp in
            try db.exec("ATTACH DATABASE '\(temp.path.replacingOccurrences(of: "'", with: "''"))' AS src")
            defer { try? db.exec("DETACH DATABASE src") }

            let version = try db.prepare("SELECT version FROM src.schema_info LIMIT 1")
            guard try version.step() else {
                throw StoreError.unsupportedSchema(found: 0, supported: Schema.currentVersion)
            }
            let sourceVersion = version.int(0)
            guard sourceVersion >= 1, sourceVersion <= Schema.currentVersion else {
                throw StoreError.unsupportedSchema(found: sourceVersion, supported: Schema.currentVersion)
            }

            return try mergeAttachedDatabase(sourceVersion: sourceVersion)
        }
    }

    /// Takes a SQLite backup snapshot of `url` into a scratch database, hands
    /// it to `body`, and always cleans up afterwards.
    private func withImportCopy<T>(of url: URL, _ body: (URL) throws -> T) throws -> T {
        let temp = FileManager.default.temporaryDirectory
            .appending(path: "nvme-import-\(UUID().uuidString).sqlite")
        defer {
            for suffix in ["", "-wal", "-shm", "-journal"] {
                try? FileManager.default.removeItem(at: URL(fileURLWithPath: temp.path + suffix))
            }
        }

        let source = try SQLiteConnection(path: url.path, flags: SQLITE_OPEN_READONLY)
        defer { source.close() }
        let snapshot = try SQLiteConnection(path: temp.path)
        try source.backup(to: snapshot)
        snapshot.close()
        return try body(temp)
    }

    /// Merges `device` and `sample` rows from the `src`-attached database.
    /// v1 sources have no `storage_key` column, so it is derived from `serial`.
    private func mergeAttachedDatabase(sourceVersion: Int) throws -> ImportResult {
        try db.transaction {
            let beforeDevices = db.totalChanges
            let deviceKeyExpr = sourceVersion == 1 ? "'serial:' || serial" : "storage_key"
            try db.exec(
                """
                INSERT OR IGNORE INTO device(
                    storage_key, serial, model, firmware, capacity_bytes,
                    bsd_name, first_seen_at, last_seen_at
                )
                SELECT
                    \(deviceKeyExpr), serial, model, firmware, capacity_bytes,
                    bsd_name, first_seen_at, last_seen_at
                FROM src.device
                """
            )
            let devices = Int(db.totalChanges - beforeDevices)
            try db.exec(
                """
                WITH source_bounds AS (
                    SELECT
                        \(deviceKeyExpr) AS storage_key,
                        MIN(first_seen_at) AS first_seen_at,
                        MAX(last_seen_at) AS last_seen_at
                    FROM src.device
                    GROUP BY \(deviceKeyExpr)
                )
                UPDATE device
                SET first_seen_at = MIN(
                        first_seen_at,
                        (SELECT first_seen_at FROM source_bounds
                         WHERE source_bounds.storage_key = device.storage_key)
                    ),
                    last_seen_at = MAX(
                        last_seen_at,
                        (SELECT last_seen_at FROM source_bounds
                         WHERE source_bounds.storage_key = device.storage_key)
                    )
                WHERE storage_key IN (SELECT storage_key FROM source_bounds)
                """
            )

            let beforeSamples = db.totalChanges
            let sourceKey = sourceVersion == 1 ? "'serial:' || sd.serial" : "sd.storage_key"
            try db.exec(
                """
                INSERT OR IGNORE INTO sample(device_id, ts, \(Schema.sampleColumnList))
                SELECT d.id, s.ts, \(Schema.prefixedSampleColumnList)
                FROM src.sample s
                JOIN src.device sd ON sd.id = s.device_id
                JOIN device d ON d.storage_key = \(sourceKey)
                """
            )
            return ImportResult(
                insertedSamples: Int(db.totalChanges - beforeSamples),
                insertedDevices: devices
            )
        }
    }

    private func importCSV(_ url: URL) throws -> ImportResult {
        let reader = try CSVRecordReader(url: url)
        guard let header = try reader.nextRecord() else {
            throw TransferError.missingColumn("serial")
        }
        let index = try Self.csvColumnIndex(for: header)

        return try db.transaction {
            var insertedSamples = 0
            var insertedDevices = 0
            var deviceIDs: [String: Int64] = [:]
            var batch: [ParsedCSVSample] = []
            batch.reserveCapacity(512)

            while let record = try reader.nextRecord() {
                guard let parsed = try Self.parseCSVSample(record, index: index) else { continue }
                batch.append(parsed)
                guard batch.count == 512 else { continue }
                let flushed = try flushCSVBatch(&batch, deviceIDs: &deviceIDs)
                insertedSamples += flushed.samples
                insertedDevices += flushed.devices
            }
            let flushed = try flushCSVBatch(&batch, deviceIDs: &deviceIDs)
            insertedSamples += flushed.samples
            insertedDevices += flushed.devices
            return ImportResult(insertedSamples: insertedSamples, insertedDevices: insertedDevices)
        }
    }

    /// Maps the (lower-cased, trimmed) CSV header to column positions and
    /// checks every required column is present.
    private static func csvColumnIndex(for header: CSVRecord) throws -> [String: Int] {
        var index: [String: Int] = [:]
        for (position, name) in header.fields.enumerated() {
            index[name.trimmingCharacters(in: .whitespaces).lowercased()] = position
        }
        for required in Self.csvColumns.dropFirst() where index[required] == nil {
            throw TransferError.missingColumn(required)
        }
        return index
    }

    private static func csvField(_ name: String, in record: CSVRecord, index: [String: Int]) throws -> String {
        guard let position = index[name], position < record.fields.count else {
            throw TransferError.badRow(line: record.line, detail: "missing value for '\(name)'")
        }
        return record.fields[position]
    }

    /// `device_key` if the CSV carries one, otherwise `serial:<serial>`.
    private static func resolveStorageKey(
        record: CSVRecord, index: [String: Int], serial: String?
    ) throws -> String {
        let explicitKey: String?
        if let position = index["device_key"] {
            guard position < record.fields.count else {
                throw TransferError.badRow(line: record.line, detail: "missing value for 'device_key'")
            }
            explicitKey = record.fields[position].isEmpty ? nil : record.fields[position]
        } else {
            explicitKey = nil
        }
        guard let storageKey = explicitKey ?? serial.map({ "serial:\($0)" }) else {
            throw TransferError.badRow(line: record.line, detail: "device_key and serial are both empty")
        }
        return storageKey
    }

    private static func parseSampleValues(record: CSVRecord, index: [String: Int]) throws -> [Int64] {
        var values: [Int64] = []
        values.reserveCapacity(Schema.sampleColumns.count)
        for column in Schema.sampleColumns {
            let text = try csvField(column, in: record, index: index)
            guard let value = Int64(text) else {
                throw TransferError.badRow(line: record.line, detail: "bad \(column) '\(text)'")
            }
            values.append(value)
        }
        return values
    }

    /// A blank line (a single empty field) is skipped; every other row must
    /// resolve a storage key, a valid timestamp and every sample column.
    private static func parseCSVSample(_ record: CSVRecord, index: [String: Int]) throws -> ParsedCSVSample? {
        if record.fields.count == 1, record.fields[0].isEmpty { return nil }

        let serialText = try csvField("serial", in: record, index: index)
        let serial = serialText.isEmpty ? nil : serialText
        let storageKey = try resolveStorageKey(record: record, index: index, serial: serial)

        let timestampText = try csvField("timestamp", in: record, index: index)
        guard let date = Transfer.date(from: timestampText) else {
            throw TransferError.badRow(line: record.line, detail: "bad timestamp '\(timestampText)'")
        }
        return ParsedCSVSample(
            storageKey: storageKey,
            serial: serial,
            model: try csvField("model", in: record, index: index),
            row: SampleRow(ts: SampleRow.timestamp(at: date), values: try parseSampleValues(record: record, index: index))
        )
    }

    /// Groups the batch by device, upserts each device once, and bulk-inserts
    /// its rows. Clears `batch` on return so callers can reuse the array.
    private func flushCSVBatch(
        _ batch: inout [ParsedCSVSample], deviceIDs: inout [String: Int64]
    ) throws -> (samples: Int, devices: Int) {
        guard !batch.isEmpty else { return (0, 0) }
        var grouped: [String: CSVBatchDevice] = [:]
        grouped.reserveCapacity(batch.count)
        for item in batch {
            if var payload = grouped[item.storageKey] {
                payload.rows.append(item.row)
                grouped[item.storageKey] = payload
            } else {
                grouped[item.storageKey] = CSVBatchDevice(
                    serial: item.serial, model: item.model, rows: [item.row]
                )
            }
        }

        var insertedSamples = 0
        var insertedDevices = 0
        for (storageKey, payload) in grouped {
            var firstSeen = Int.max
            var lastSeen = Int.min
            for row in payload.rows {
                firstSeen = min(firstSeen, row.ts)
                lastSeen = max(lastSeen, row.ts)
            }

            let deviceID: Int64
            if let cached = deviceIDs[storageKey] {
                deviceID = cached
                try updateDeviceSeen(id: cached, firstSeen: firstSeen, lastSeen: lastSeen)
            } else {
                let ensured = try ensureDevice(
                    storageKey: storageKey,
                    serial: payload.serial,
                    model: payload.model,
                    firstSeen: firstSeen,
                    lastSeen: lastSeen
                )
                deviceID = ensured.id
                deviceIDs[storageKey] = ensured.id
                if ensured.inserted { insertedDevices += 1 }
            }
            insertedSamples += try bulkInsert(rows: payload.rows, deviceID: deviceID, replace: false)
        }
        batch.removeAll(keepingCapacity: true)
        return (insertedSamples, insertedDevices)
    }

    /// Devices that only exist in a CSV have no firmware/capacity/BSD name.
    private func ensureDevice(
        storageKey: String,
        serial: String?,
        model: String,
        firstSeen: Int,
        lastSeen: Int
    ) throws -> (id: Int64, inserted: Bool) {
        let lookup = try db.prepare("SELECT id FROM device WHERE storage_key = ?1")
        try lookup.bind(1, storageKey)
        if try lookup.step() {
            let id = lookup.int64(0)
            try updateDeviceSeen(id: id, firstSeen: firstSeen, lastSeen: lastSeen)
            return (id, false)
        }

        let insert = try db.prepare(
            """
            INSERT INTO device(
                storage_key, serial, model, firmware, capacity_bytes, bsd_name,
                first_seen_at, last_seen_at
            )
            VALUES (?1, ?2, ?3, '', 0, '', ?4, ?5)
            RETURNING id
            """
        )
        try insert.bind(1, storageKey)
        try insert.bind(2, serial)
        try insert.bind(3, model)
        try insert.bind(4, firstSeen)
        try insert.bind(5, lastSeen)
        guard try insert.step() else { throw StoreError.deviceNotFound(storageKey) }
        return (insert.int64(0), true)
    }

    private func updateDeviceSeen(id: Int64, firstSeen: Int, lastSeen: Int) throws {
        let update = try db.prepare(
            """
            UPDATE device
            SET first_seen_at = MIN(first_seen_at, ?2),
                last_seen_at = MAX(last_seen_at, ?3)
            WHERE id = ?1
            """
        )
        try update.bind(1, id)
        try update.bind(2, firstSeen)
        try update.bind(3, lastSeen)
        try update.run()
    }

    // MARK: - CSV plumbing

    private func csvQuote(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
