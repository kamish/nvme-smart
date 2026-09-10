import Foundation
import NVMeCore

// MARK: - Streaming import and collector isolation

extension SelfTest {
    static func checkCSVStrictStream(_ root: URL) async throws {
        let csv = try await checkStreamRoundTrip(root)
        try await checkMalformedCSVRollback(root, validCSV: csv)
        try await checkLegacyCSVImport(root)
    }

    /// A 1,100-row export/import round-trip, exercising the chunked writer
    /// and reader together with multiline/CSV-quoted device metadata.
    private static func checkStreamRoundTrip(_ root: URL) async throws -> URL {
        let source = try HistoryStore(url: root.appending(path: "stream-source.sqlite"))
        let model = "Line one\nLine two, \"quoted\""
        let sourceDevice = NVMeDevice(
            bsdName: "disk6",
            model: model,
            serial: nil,
            storageKey: "boot:test:csv",
            firmware: "",
            capacityBytes: 0
        )
        let deviceID = try await source.upsertDevice(sourceDevice)
        let rows = (0..<1_100).map { index in
            SampleRow(
                ts: 1_700_000_000 + index * 60,
                temperatureKelvin: 290 + Int64(index % 20),
                dataUnitsWritten: Int64(index)
            )
        }
        _ = try await source.insert(rows: rows, deviceID: deviceID)

        let csv = root.appending(path: "stream.csv")
        try await source.exportCSV(to: csv)
        let target = try HistoryStore(url: root.appending(path: "stream-target.sqlite"))
        let result = try await target.importFile(csv)
        try expect(result.insertedDevices == 1, "stream import inserted \(result.insertedDevices) devices")
        try expect(result.insertedSamples == 1_100, "stream import inserted \(result.insertedSamples) rows")
        guard let importedDevice = try await target.devices().first else {
            throw ProbeError.failed("stream import has no device")
        }
        try expect(importedDevice.storageKey == sourceDevice.storageKey, "CSV changed device key")
        try expect(importedDevice.serial == nil, "CSV changed nil serial")
        try expect(importedDevice.model == model, "CSV multiline model did not round-trip")
        return csv
    }

    /// Every malformed CSV is rejected, and the rejection leaves no partial
    /// rows behind: the import runs inside one transaction.
    private static func checkMalformedCSVRollback(_ root: URL, validCSV: URL) async throws {
        let validData = try Data(contentsOf: validCSV)
        let malformedSuffixes = [
            Data("\"junk\"x\n".utf8),
            Data("\"unterminated".utf8)
        ]
        for (index, suffix) in malformedSuffixes.enumerated() {
            let malformed = root.appending(path: "malformed-\(index).csv")
            var data = validData
            data.append(suffix)
            try data.write(to: malformed)
            let rollbackStore = try HistoryStore(
                url: root.appending(path: "malformed-target-\(index).sqlite")
            )
            var rejected = false
            do {
                _ = try await rollbackStore.importFile(malformed)
            } catch {
                rejected = true
            }
            try expect(rejected, "malformed CSV \(index) was accepted")
            let rollbackCounts = try await rollbackStore.counts()
            try expect(
                rollbackCounts.devices == 0 && rollbackCounts.samples == 0,
                "malformed CSV \(index) left partial data"
            )
        }
    }

    /// A hand-written CSV in the pre-`device_key` column layout must still
    /// import, deriving the storage key from `serial`.
    private static func checkLegacyCSVImport(_ root: URL) async throws {
        let legacyColumns = ["serial", "model", "timestamp"]
            + SMARTAttribute.allCases.map(\.column)
        let legacyRow = [
            "\"LEGACY-CSV\"",
            "\"Legacy CSV\"",
            Transfer.iso(Date(timeIntervalSince1970: 1_700_000_000))
        ] + Array(repeating: "0", count: SMARTAttribute.allCases.count)
        let legacyURL = root.appending(path: "legacy.csv")
        try (legacyColumns.joined(separator: ",") + "\n"
            + legacyRow.joined(separator: ",") + "\n")
            .write(to: legacyURL, atomically: true, encoding: .utf8)
        let legacyStore = try HistoryStore(url: root.appending(path: "legacy-target.sqlite"))
        let legacyResult = try await legacyStore.importFile(legacyURL)
        try expect(legacyResult.insertedSamples == 1, "legacy CSV was not imported")
        try expect(
            try await legacyStore.devices().first?.storageKey == "serial:LEGACY-CSV",
            "legacy CSV did not derive its storage key"
        )
    }

    static func checkHistoryWindow(_ root: URL) async throws {
        let store = try HistoryStore(url: root.appending(path: "window.sqlite"))
        let deviceID = try await store.upsertDevice(device(serial: "WINDOW-1"))
        let rows = [
            SampleRow(ts: 100, dataUnitsWritten: 1),
            SampleRow(ts: 200, dataUnitsWritten: 2),
            SampleRow(ts: 300, dataUnitsWritten: 3)
        ]
        _ = try await store.insert(rows: rows, deviceID: deviceID)

        let window = try await store.historyWindow(deviceID: deviceID, from: 200, to: 300)
        try expect(window.rows.map(\.ts) == [200, 300], "history bounds are not inclusive")
        try expect(window.baseline?.ts == 100, "history baseline is not strictly before from")
        try expect(window.latest?.ts == 300, "history latest disagrees with loaded rows")
        try expect(window.sampleCount == 3, "history count is \(window.sampleCount), want 3")

        let empty = try await store.historyWindow(deviceID: deviceID, from: 400, to: 500)
        try expect(empty.rows.isEmpty, "empty history window returned rows")
        try expect(empty.baseline?.ts == 300, "empty history window lost its baseline")
        try expect(empty.latest?.ts == 300, "empty history window lost database latest")
        try expect(empty.sampleCount == 3, "empty history window changed total count")
    }

    static func checkCollectorIsolation(_ root: URL) async throws {
        try await checkCollectorOrder(
            root.appending(path: "collector-fail-first.sqlite"),
            order: ["disk-fail", "disk-ok"]
        )
        try await checkCollectorOrder(
            root.appending(path: "collector-fail-last.sqlite"),
            order: ["disk-ok", "disk-fail"]
        )
    }

    @MainActor
    private static func checkCollectorOrder(_ url: URL, order: [String]) async throws {
        let store = try HistoryStore(url: url)
        let collector = Collector(
            store: store,
            discover: {
                order.map { bsdName in
                    NVMeDevice(
                        bsdName: bsdName,
                        model: Thread.isMainThread ? "main" : "background",
                        serial: bsdName,
                        storageKey: "serial:\(bsdName)",
                        firmware: "",
                        capacityBytes: 0
                    )
                }
            },
            readSample: { bsdName, now in
                if bsdName == "disk-fail" {
                    throw InjectedReadError()
                }
                return SampleRow(
                    ts: SampleRow.timestamp(at: now),
                    dataUnitsWritten: 1
                )
            }
        )
        await collector.refreshDevices()
        try expect(collector.devices.count == 2, "collector discovery lost a device")
        try expect(
            collector.devices.allSatisfy { $0.device.model == "background" },
            "collector discovery ran on the main thread"
        )

        await collector.collect(force: true)
        try expect(
            collector.lastError?.contains("disk-fail") == true,
            "collector lost the failing BSD name for order \(order)"
        )
        let counts = try await store.counts()
        try expect(counts.samples == 1, "collector stored \(counts.samples) successful samples, want 1")
    }
}

private struct InjectedReadError: Error, Sendable {}
