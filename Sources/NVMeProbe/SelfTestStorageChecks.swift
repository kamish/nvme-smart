import Foundation
import NVMeCore

// MARK: - Storage

extension SelfTest {
    static func checkInsertDedup(_ root: URL) async throws {
        let store = try HistoryStore(url: root.appending(path: "dedup.sqlite"))
        let deviceID = try await store.upsertDevice(device(serial: "DEDUP-1"))
        let row = SampleRow(ts: 1_700_000_000, dataUnitsWritten: 10)

        try await store.insert(row: row, deviceID: deviceID)
        try await store.insert(row: row, deviceID: deviceID, replace: false)
        var counts = try await store.counts()
        try expect(counts.samples == 1, "duplicate insert produced \(counts.samples) rows")
        let kept = try await store.latestSample(deviceID: deviceID)
        try expect(kept?.dataUnitsWritten == 10, "OR IGNORE must keep the existing row")

        var updated = row
        updated.dataUnitsWritten = 99
        try await store.insert(row: updated, deviceID: deviceID, replace: true)
        counts = try await store.counts()
        try expect(counts.samples == 1, "replace changed the row count")
        let latest = try await store.latestSample(deviceID: deviceID)
        try expect(latest?.dataUnitsWritten == 99, "replace did not update the row")
    }

    /// A sample collected at any instant must be visible to a window that ends
    /// at that instant or later — the guarantee `SampleRow.timestamp(at:)`
    /// exists to provide.
    ///
    /// Every sub-second fraction is exercised because the failure is fractional:
    /// a reader that truncated its bound instead of rounding would lose every
    /// sample collected past the half second, i.e. half of all manual collects,
    /// while passing any whole-second test.
    static func checkFreshSampleVisible(_ root: URL) async throws {
        let store = try HistoryStore(url: root.appending(path: "fresh.sqlite"))

        for tenths in 0..<10 {
            let collectedAt = Date(timeIntervalSince1970: 1_700_000_000 + Double(tenths) / 10)
            let readAt = collectedAt.addingTimeInterval(0.05)  // reload runs just after
            let deviceID = try await store.upsertDevice(device(serial: "FRESH-\(tenths)"))

            let row = SampleRow(
                ts: SampleRow.timestamp(at: collectedAt), dataUnitsWritten: Int64(tenths)
            )
            try await store.insert(row: row, deviceID: deviceID)

            let to = SampleRow.timestamp(at: readAt)
            let window = try await store.rows(deviceID: deviceID, from: to - 3600, to: to)
            try expect(
                window.last?.ts == row.ts,
                "sample collected at +0.\(tenths)s is invisible to a window ending at \(to)"
            )
            try expect(
                SampleRow.timestamp(at: collectedAt) <= to,
                "timestamp(at:) is not monotone across +0.\(tenths)s"
            )
        }
    }

    /// Every attribute owns one distinct column and one distinct `SampleRow`
    /// field: `raw` reads back the field it names, a row whose 15 counters all
    /// differ survives a store round-trip unchanged, and the CSV header carries
    /// exactly one column per attribute. Together these pin the storage layout
    /// end to end — the `sample` DDL, `Schema.sampleFields` and the keypath
    /// table cannot drift apart without failing here.
    static func checkSampleLayout(_ root: URL) async throws {
        let row = SampleRow(
            ts: 1_700_000_000,
            criticalWarning: 1, temperatureKelvin: 302, availableSpare: 3,
            availableSpareThreshold: 4, percentageUsed: 5, dataUnitsRead: 6,
            dataUnitsWritten: 7, hostReadCommands: 8, hostWriteCommands: 9,
            controllerBusyTime: 10, powerCycles: 11, powerOnHours: 12,
            unsafeShutdowns: 13, mediaErrors: 14, errorLogEntries: 15
        )
        // Every expected value is distinct, so any keypath mismapping fails.
        // Temperature reads 29 because the row stores kelvin.
        let expected: [SMARTAttribute: Int64] = [
            .criticalWarning: 1, .temperature: 29, .availableSpare: 3,
            .availableSpareThreshold: 4, .percentageUsed: 5, .dataUnitsRead: 6,
            .dataUnitsWritten: 7, .hostReadCommands: 8, .hostWriteCommands: 9,
            .controllerBusyTime: 10, .powerCycles: 11, .powerOnHours: 12,
            .unsafeShutdowns: 13, .mediaErrors: 14, .errorLogEntries: 15
        ]
        try expect(
            expected.count == SMARTAttribute.allCases.count,
            "expectation table covers \(expected.count) of \(SMARTAttribute.allCases.count) attributes"
        )
        for attribute in SMARTAttribute.allCases {
            try expect(
                attribute.raw(row) == expected[attribute],
                "\(attribute.rawValue).raw returned \(attribute.raw(row)), want \(expected[attribute] ?? -1)"
            )
        }

        let store = try HistoryStore(url: root.appending(path: "layout.sqlite"))
        let deviceID = try await store.upsertDevice(device(serial: "LAYOUT-1"))
        try await store.insert(row: row, deviceID: deviceID)
        let stored = try await store.latestSample(deviceID: deviceID)
        try expect(stored == row, "sample changed shape across a store round-trip: \(String(describing: stored))")

        let csv = root.appending(path: "layout.csv")
        try await store.exportCSV(to: csv)
        let header = try String(contentsOf: csv, encoding: .utf8)
            .split(separator: "\n")[0]
            .split(separator: ",")
            .map(String.init)
        let want = ["device_key", "serial", "model", "timestamp"]
            + SMARTAttribute.allCases.map(\.column)
        try expect(header.count == want.count, "CSV header has \(header.count) columns, want \(want.count)")
        try expect(Set(header) == Set(want), "CSV header \(header) does not match \(want)")
    }

    static func checkCSVRoundTrip(_ root: URL) async throws {
        let source = try HistoryStore(url: root.appending(path: "csv-source.sqlite"))
        let deviceID = try await source.upsertDevice(device(serial: "CSV-1", model: "Test, \"quoted\" SSD"))
        let rows = (0..<50).map { index in
            SampleRow(
                ts: 1_700_000_000 + index * 3600,
                temperatureKelvin: 300 + Int64(index % 10),
                percentageUsed: 1,
                dataUnitsWritten: Int64(index) * 5_000
            )
        }
        _ = try await source.insert(rows: rows, deviceID: deviceID)

        let csv = root.appending(path: "history.csv")
        try await source.exportCSV(to: csv)

        let target = try HistoryStore(url: root.appending(path: "csv-target.sqlite"))
        let result = try await target.importFile(csv)
        try expect(result.insertedSamples == 50, "imported \(result.insertedSamples) samples, want 50")
        try expect(result.insertedDevices == 1, "imported \(result.insertedDevices) devices, want 1")

        guard let targetDevice = try await target.devices().first else {
            throw ProbeError.failed("imported database has no device")
        }
        let imported = try await target.rows(
            deviceID: targetDevice.id, from: 0, to: Int(Date().timeIntervalSince1970) + 1_000_000
        )
        try expect(imported.count == rows.count, "row count \(imported.count) != \(rows.count)")
        for (original, copy) in zip(rows, imported) {
            try expect(original.ts == copy.ts, "ts \(copy.ts) != \(original.ts)")
            try expect(
                original.dataUnitsWritten == copy.dataUnitsWritten,
                "written \(copy.dataUnitsWritten) != \(original.dataUnitsWritten) at ts \(copy.ts)"
            )
            try expect(
                original.temperatureKelvin == copy.temperatureKelvin,
                "temperature mismatch at ts \(copy.ts)"
            )
        }
        try expect(
            targetDevice.model == "Test, \"quoted\" SSD",
            "model survived CSV quoting incorrectly: \(targetDevice.model)"
        )

        // Re-importing the same CSV must not duplicate anything.
        let again = try await target.importFile(csv)
        try expect(again.insertedSamples == 0, "re-import inserted \(again.insertedSamples) samples")
    }
}
