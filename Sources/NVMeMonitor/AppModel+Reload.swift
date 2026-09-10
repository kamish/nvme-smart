import Foundation
import NVMeCore

// MARK: - Collection and history reload

extension AppModel {
    func start() async {
        isBusy = true
        defer { isBusy = false }
        if let collector {
            // Installed after `start()` so the launch catch-up collection does not
            // schedule a reload that the explicit one below already performs.
            await collector.start()
            collector.onCollected = { [weak self] didInsert, error in
                guard let self, !isBusy else { return }
                lastError = error
                if didInsert { requestReload() }
            }
        }
        let reload = requestReload()
        await reload.value
        lastError = collector?.lastError
    }

    /// Switches the visible device and reloads. No-ops on a repeat selection.
    func selectDevice(id: Int64?) {
        guard id != selectedDeviceID else { return }
        selectedDeviceID = id
        clearDeviceHistory()
        persistSelection()
        requestReload()
    }

    func setRange(_ newRange: ChartRange) {
        guard newRange != range else { return }
        range = newRange
        UserDefaults.standard.set(newRange.rawValue, forKey: SettingsKey.chartRange)

        let requiredFrom = SampleRow.timestamp(
            at: loadedAt.addingTimeInterval(-newRange.duration)
        )
        if loadedDeviceID == selectedDeviceID,
           let loadedFrom,
           loadedFrom <= requiredFrom {
            reloadGeneration &+= 1
            recomputeWindows()
        } else {
            clearRangeHistory()
            requestReload()
        }
    }

    private func persistSelection() {
        guard let storageKey = selectedDevice?.storageKey else { return }
        UserDefaults.standard.set(storageKey, forKey: SettingsKey.selectedDeviceKey)
    }

    @discardableResult
    func requestReload() -> Task<Void, Never> {
        reloadGeneration &+= 1
        let token = reloadGeneration
        let requestedDeviceID = selectedDeviceID
        let requestedRange = range
        let now = Date()
        return Task { [weak self] in
            guard let self else { return }
            await loadHistory(
                token: token,
                requestedDeviceID: requestedDeviceID,
                requestedRange: requestedRange,
                now: now
            )
        }
    }

    private func loadHistory(
        token: Int,
        requestedDeviceID: Int64?,
        requestedRange: ChartRange,
        now: Date
    ) async {
        guard let store else { return }
        do {
            let loadedDevices = try await store.devices()
            guard let resolvedID = resolveDeviceID(from: loadedDevices, requested: requestedDeviceID),
                  let device = loadedDevices.first(where: { $0.id == resolvedID })
            else {
                guard canCommit(
                    token: token, requestedDeviceID: requestedDeviceID, requestedRange: requestedRange
                ) else { return }
                commitEmpty(devices: loadedDevices, selectedDeviceID: nil, now: now)
                return
            }

            let duration = max(requestedRange.duration, 30 * 24 * 3600)
            let to = SampleRow.timestamp(at: now)
            let from = SampleRow.timestamp(at: now.addingTimeInterval(-duration))
            let window = try await store.historyWindow(deviceID: device.id, from: from, to: to)

            guard canCommit(
                token: token, requestedDeviceID: requestedDeviceID, requestedRange: requestedRange
            ) else { return }
            commitLoaded(devices: loadedDevices, resolvedID: resolvedID, window: window, from: from, now: now)
        } catch {
            guard canCommit(
                token: token, requestedDeviceID: requestedDeviceID, requestedRange: requestedRange
            ) else { return }
            lastError = String(describing: error)
        }
    }

    /// The requested device if it is still present, otherwise the persisted
    /// selection, otherwise the first device.
    private func resolveDeviceID(from devices: [StoredDevice], requested: Int64?) -> Int64? {
        if let requested, devices.contains(where: { $0.id == requested }) {
            return requested
        }
        let saved = UserDefaults.standard.string(forKey: SettingsKey.selectedDeviceKey) ?? ""
        return devices.first(where: { $0.storageKey == saved })?.id ?? devices.first?.id
    }

    private func commitLoaded(
        devices: [StoredDevice], resolvedID: Int64, window: HistoryWindow, from: Int, now: Date
    ) {
        self.devices = devices
        selectedDeviceID = resolvedID
        persistSelection()
        rows = window.rows
        baseline = window.baseline
        latest = window.latest
        sampleCount = window.sampleCount
        loadedAt = now
        loadedFrom = from
        loadedDeviceID = resolvedID
        recomputeWindows()
    }

    private func canCommit(
        token: Int,
        requestedDeviceID: Int64?,
        requestedRange: ChartRange
    ) -> Bool {
        token == reloadGeneration
            && selectedDeviceID == requestedDeviceID
            && range == requestedRange
    }

    private func clearRangeHistory() {
        rangeRows = []
        rangeBaseline = nil
        seriesCache.removeAll()
        seriesRevision &+= 1
    }

    private func clearDeviceHistory() {
        rows = []
        baseline = nil
        latest = nil
        endurance = .unavailable
        sampleCount = 0
        loadedFrom = nil
        loadedDeviceID = nil
        clearRangeHistory()
    }

    private func commitEmpty(
        devices: [StoredDevice],
        selectedDeviceID: Int64?,
        now: Date
    ) {
        self.devices = devices
        self.selectedDeviceID = selectedDeviceID
        clearDeviceHistory()
        loadedAt = now
    }

    /// Splits the loaded rows into the on-screen range window and the 30-day
    /// window used for the endurance numbers.
    private func recomputeWindows() {
        let rangeStart = SampleRow.timestamp(
            at: loadedAt.addingTimeInterval(-range.duration)
        )
        rangeRows = rows.filter { $0.ts >= rangeStart }
        rangeBaseline = rows.last(where: { $0.ts < rangeStart }) ?? baseline

        let enduranceStart = SampleRow.timestamp(
            at: loadedAt.addingTimeInterval(-30 * 24 * 3600)
        )
        let enduranceRows = rows.filter { $0.ts >= enduranceStart }
        let enduranceBaseline = rows.last(where: { $0.ts < enduranceStart }) ?? baseline
        if let latest {
            endurance = EnduranceCalculator.estimate(
                rows: enduranceRows,
                baseline: enduranceBaseline,
                latest: latest,
                now: loadedAt
            )
        } else {
            endurance = .unavailable
        }
        seriesCache.removeAll()
        seriesRevision &+= 1
    }
}
