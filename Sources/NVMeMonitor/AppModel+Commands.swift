import Foundation
import NVMeCore

// MARK: - Series, collection and import / export

extension AppModel {
    func series(for attribute: SMARTAttribute) -> AttributeSeries {
        _ = seriesRevision
        if let cached = seriesCache[attribute] { return cached }
        let series = SeriesBuilder.build(
            rows: rangeRows,
            baseline: rangeBaseline,
            attribute: attribute,
            range: range
        )
        seriesCache[attribute] = series
        return series
    }

    func collectNow() async {
        guard !isBusy else { return }
        guard let collector else { return }
        isBusy = true
        defer { isBusy = false }
        await collector.collect(force: true)
        let reload = requestReload()
        await reload.value
        lastError = collector.lastError
    }

    func setInterval(minutes: Int) {
        collector?.setInterval(minutes: minutes)
    }

    func exportDatabase(to url: URL) async -> String {
        guard let store else { return "Database unavailable" }
        do {
            try await store.exportDatabase(to: url)
            return "Exported database to \(url.lastPathComponent)"
        } catch {
            return String(describing: error)
        }
    }

    func exportCSV(to url: URL) async -> String {
        guard let store else { return "Database unavailable" }
        do {
            try await store.exportCSV(to: url)
            return "Exported CSV to \(url.lastPathComponent)"
        } catch {
            return String(describing: error)
        }
    }

    func importFile(_ url: URL) async -> String {
        guard let store else { return "Database unavailable" }
        do {
            let result = try await store.importFile(url)
            let reload = requestReload()
            await reload.value
            return "Imported \(result.insertedSamples) samples, \(result.insertedDevices) devices. "
                + "Existing samples are kept."
        } catch {
            return String(describing: error)
        }
    }
}
