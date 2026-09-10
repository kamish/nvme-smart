import Foundation
import NVMeCore
import SQLite3

// MARK: - Round-trips and schema migration

extension SelfTest {
    static func checkDatabaseRoundTrip(_ root: URL) async throws {
        let source = try HistoryStore(url: root.appending(path: "db-source.sqlite"))
        let deviceID = try await source.upsertDevice(device(serial: "DB-1"))
        let rows = (0..<30).map { SampleRow(ts: 1_700_000_000 + $0 * 3600, dataUnitsWritten: Int64($0) * 100) }
        _ = try await source.insert(rows: rows, deviceID: deviceID)

        let exported = root.appending(path: "export.sqlite")
        try await source.exportDatabase(to: exported)
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: exported.path + suffix)
            try expect(
                !FileManager.default.fileExists(atPath: sidecar.path),
                "export left a \(suffix) sidecar"
            )
        }

        let target = try HistoryStore(url: root.appending(path: "db-target.sqlite"))
        let first = try await target.importFile(exported)
        try expect(first.insertedSamples == 30, "imported \(first.insertedSamples) samples, want 30")
        try expect(first.insertedDevices == 1, "imported \(first.insertedDevices) devices, want 1")

        let second = try await target.importFile(exported)
        try expect(second.insertedSamples == 0, "merge is not idempotent: \(second.insertedSamples)")
        try expect(second.insertedDevices == 0, "merge re-inserted a device")

        let counts = try await target.counts()
        let sourceCounts = try await source.counts()
        try expect(
            counts.samples == sourceCounts.samples && counts.devices == sourceCounts.devices,
            "counts differ after round-trip: \(counts) vs \(sourceCounts)"
        )
    }

    static func checkSafeExportDestination(_ root: URL) async throws {
        let sourceURL = root.appending(path: "protected-source.sqlite")
        let source = try HistoryStore(url: sourceURL)
        let deviceID = try await source.upsertDevice(device(serial: "PROTECTED-1"))
        let row = SampleRow(
            ts: 1_700_000_000,
            criticalWarning: 1, temperatureKelvin: 302, availableSpare: 3,
            availableSpareThreshold: 4, percentageUsed: 5, dataUnitsRead: 6,
            dataUnitsWritten: 7, hostReadCommands: 8, hostWriteCommands: 9,
            controllerBusyTime: 10, powerCycles: 11, powerOnHours: 12,
            unsafeShutdowns: 13, mediaErrors: 14, errorLogEntries: 15
        )
        try await source.insert(row: row, deviceID: deviceID)

        let symlink = root.appending(path: "source-alias.sqlite")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: sourceURL)
        for destination in [sourceURL, symlink, URL(fileURLWithPath: sourceURL.path + "-wal")] {
            do {
                try await source.exportDatabase(to: destination)
                throw ProbeError.failed("database export accepted source alias \(destination.lastPathComponent)")
            } catch let error as TransferError {
                guard case .unsafeDestination = error else { throw error }
            }
            do {
                try await source.exportCSV(to: destination)
                throw ProbeError.failed("CSV export accepted source alias \(destination.lastPathComponent)")
            } catch let error as TransferError {
                guard case .unsafeDestination = error else { throw error }
            }
        }

        try expect(
            try await source.latestSample(deviceID: deviceID) == row,
            "rejected export changed the active database"
        )
        try await source.insert(
            row: SampleRow(ts: row.ts + 1, dataUnitsWritten: row.dataUnitsWritten + 1),
            deviceID: deviceID
        )
        try expect(
            try await source.sampleCount(deviceID: deviceID) == 2,
            "active database stopped accepting writes after rejected export"
        )

        let replacement = root.appending(path: "existing-export.sqlite")
        try Data("old export".utf8).write(to: replacement)
        try await source.exportDatabase(to: replacement)
        let target = try HistoryStore(url: root.appending(path: "replaced-target.sqlite"))
        let imported = try await target.importFile(replacement)
        try expect(imported.insertedSamples == 2, "atomic replacement exported \(imported.insertedSamples) samples")

        let hardLink = root.appending(path: "source-hard-link.sqlite")
        try FileManager.default.linkItem(at: sourceURL, to: hardLink)
        do {
            try await source.exportDatabase(to: hardLink)
            throw ProbeError.failed("database export accepted a hard-link alias")
        } catch let error as TransferError {
            guard case .unsafeDestination = error else { throw error }
        }
        do {
            try await source.exportCSV(to: hardLink)
            throw ProbeError.failed("CSV export accepted a hard-link alias")
        } catch let error as TransferError {
            guard case .unsafeDestination = error else { throw error }
        }
    }

    static func checkLiveDatabaseImport(_ root: URL) async throws {
        let source = try HistoryStore(url: root.appending(path: "live-source.sqlite"))
        let deviceID = try await source.upsertDevice(device(serial: "LIVE-1"))
        let rows = [
            SampleRow(ts: 1_700_000_000, dataUnitsWritten: 10),
            SampleRow(ts: 1_700_000_060, dataUnitsWritten: 20)
        ]
        _ = try await source.insert(rows: rows, deviceID: deviceID)

        let target = try HistoryStore(url: root.appending(path: "live-target.sqlite"))
        let result = try await target.importFile(source.url)
        try expect(result.insertedDevices == 1, "live import inserted \(result.insertedDevices) devices")
        try expect(result.insertedSamples == rows.count, "live import lost WAL-backed samples")
        guard let importedDevice = try await target.devices().first else {
            throw ProbeError.failed("live import created no device")
        }
        try expect(
            try await target.rows(deviceID: importedDevice.id, from: 0, to: Int.max) == rows,
            "live import did not preserve complete rows"
        )
        try expect(
            try await source.rows(deviceID: deviceID, from: 0, to: Int.max) == rows,
            "live import modified the source database"
        )
    }

    static func checkDatabaseMergeBounds(_ root: URL) async throws {
        let target = try HistoryStore(url: root.appending(path: "merge-target.sqlite"))
        let source = try HistoryStore(url: root.appending(path: "merge-source.sqlite"))
        let targetDevice = device(serial: "MERGE-1")
        let targetID = try await target.upsertDevice(
            targetDevice, now: Date(timeIntervalSince1970: 100)
        )
        try await target.insert(
            row: SampleRow(ts: 100, dataUnitsWritten: 10), deviceID: targetID
        )

        let sourceDevice = device(serial: "MERGE-1")
        let sourceID = try await source.upsertDevice(
            sourceDevice, now: Date(timeIntervalSince1970: 50)
        )
        _ = try await source.upsertDevice(sourceDevice, now: Date(timeIntervalSince1970: 200))
        _ = try await source.insert(
            rows: [
                SampleRow(ts: 100, dataUnitsWritten: 999),
                SampleRow(ts: 200, dataUnitsWritten: 20)
            ],
            deviceID: sourceID
        )

        let first = try await target.importFile(source.url)
        try expect(first.insertedDevices == 0, "merge inserted \(first.insertedDevices) existing devices")
        try expect(first.insertedSamples == 1, "merge inserted \(first.insertedSamples) samples, want 1")
        guard let merged = try await target.devices().first else {
            throw ProbeError.failed("merge removed the target device")
        }
        try expect(
            Int(merged.firstSeen.timeIntervalSince1970) == 50
                && Int(merged.lastSeen.timeIntervalSince1970) == 200,
            "merge did not widen seen bounds"
        )
        try expect(
            try await target.latestSample(deviceID: targetID)?.dataUnitsWritten == 20,
            "merge did not add the new sample"
        )
        try expect(
            try await target.rows(deviceID: targetID, from: 100, to: 100).first?.dataUnitsWritten == 10,
            "merge replaced a conflicting target sample"
        )

        let second = try await target.importFile(source.url)
        try expect(
            second.insertedDevices == 0 && second.insertedSamples == 0,
            "repeated merge was not idempotent: \(second)"
        )
    }

    static func checkDeviceIdentity(_ root: URL) async throws {
        let store = try HistoryStore(url: root.appending(path: "identity.sqlite"))
        let first = NVMeDevice(
            bsdName: "disk7",
            model: "Identical NVMe",
            serial: nil,
            storageKey: "boot:test:registry:7",
            firmware: "1.0",
            capacityBytes: 1_000_000
        )
        let second = NVMeDevice(
            bsdName: "disk8",
            model: "Identical NVMe",
            serial: nil,
            storageKey: "boot:test:registry:8",
            firmware: "1.0",
            capacityBytes: 1_000_000
        )
        let firstID = try await store.upsertDevice(first)
        let secondID = try await store.upsertDevice(second)
        try expect(firstID != secondID, "nil-serial devices shared a stored id")

        try await store.insert(
            row: SampleRow(ts: 1_700_000_000, dataUnitsWritten: 1),
            deviceID: firstID
        )
        try await store.insert(
            row: SampleRow(ts: 1_700_000_000, dataUnitsWritten: 2),
            deviceID: secondID
        )
        let counts = try await store.counts()
        try expect(counts.devices == 2, "stored \(counts.devices) identity rows, want 2")
        try expect(counts.samples == 2, "stored \(counts.samples) identity samples, want 2")
        let stored = try await store.devices()
        try expect(stored.allSatisfy { $0.serial == nil }, "missing serial became synthetic")
        try expect(
            Set(stored.map(\.storageKey)) == Set([first.storageKey, second.storageKey]),
            "storage keys changed during persistence"
        )
    }

    static func checkSchemaV1Migration(_ root: URL) async throws {
        let url = root.appending(path: "schema-v1.sqlite")
        try createV1Fixture(at: url)
        let store = try HistoryStore(url: url)
        let devices = try await store.devices()
        let counts = try await store.counts()

        try expect(Set(devices.map(\.id)) == Set([7, 11]), "migration changed device ids")
        try expect(
            Set(devices.map(\.storageKey))
                == Set(["serial:LEGACY-7", "serial:LEGACY-11"]),
            "migration did not derive legacy storage keys"
        )
        try expect(counts.devices == 2, "migration kept \(counts.devices) devices, want 2")
        try expect(counts.samples == 2, "migration kept \(counts.samples) samples, want 2")
        for device in devices {
            try expect(
                try await store.sampleCount(deviceID: device.id) == 1,
                "migration lost the sample for device \(device.id)"
            )
        }
        // The migrated schema must accept writes, not just reads: a rebuild that
        // leaves the temporary parent name in the REFERENCES clause passes every
        // assertion above and fails here with "no such table: main.device_v2".
        try await store.insert(row: SampleRow(ts: 300, dataUnitsWritten: 42), deviceID: 7)
        try expect(
            try await store.sampleCount(deviceID: 7) == 2,
            "migrated schema rejects new samples"
        )
        try expect(
            try queryText(url, "SELECT \"table\" FROM pragma_foreign_key_list('sample')") == "device",
            "migrated sample references the wrong parent table"
        )
        try expect(
            try queryText(url, "SELECT version FROM schema_info") == "3",
            "v1 migration did not land on schema version 3"
        )
    }

    /// A v2 database as the shipped v1→v2 migration left it: `sample.device_id`
    /// points at the temporary parent `device_v2`, so reads work and every write
    /// fails. Opening it must rebuild `sample`, keep the rows, and accept writes.
    static func checkSchemaV2Repair(_ root: URL) async throws {
        let url = root.appending(path: "schema-v2-broken.sqlite")
        try createBrokenV2Fixture(at: url)
        let store = try HistoryStore(url: url)

        try expect(try await store.counts().samples == 1, "repair lost samples")
        try expect(
            try await store.devices().map(\.storageKey) == ["serial:BROKEN-3"],
            "repair changed the device row"
        )
        try await store.insert(row: SampleRow(ts: 200, dataUnitsWritten: 42), deviceID: 3)
        try expect(
            try await store.sampleCount(deviceID: 3) == 2,
            "repaired schema still rejects new samples"
        )
        try expect(
            try queryText(url, "SELECT \"table\" FROM pragma_foreign_key_list('sample')") == "device",
            "sample still references the wrong parent table"
        )
        try expect(
            try queryText(url, "SELECT version FROM schema_info") == "3",
            "repair did not record schema version 3"
        )
    }

    /// Reads one text value through a private connection, so schema assertions
    /// can inspect the file without reaching into `HistoryStore`'s connection.
    private static func queryText(_ url: URL, _ sql: String) throws -> String {
        var database: OpaquePointer?
        guard sqlite3_open(url.path, &database) == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw ProbeError.failed("cannot open \(url.lastPathComponent)")
        }
        defer { sqlite3_close(database) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ProbeError.failed(
                "cannot prepare '\(sql)': \(String(cString: sqlite3_errmsg(database)))"
            )
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else {
            throw ProbeError.failed("'\(sql)' returned no row")
        }
        return String(cString: text)
    }
}
