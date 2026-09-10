import Foundation
import NVMeCore
import Observation
import SwiftUI

@Observable
@MainActor
final class AppModel {
    static let shared = AppModel()

    var devices: [StoredDevice] = []
    var selectedDeviceID: Int64?
    var range: ChartRange
    var latest: SampleRow?
    var endurance: EnduranceEstimate = .unavailable
    var sampleCount = 0
    var seriesRevision = 0
    var isBusy = false
    var lastError: String?

    /// Set when the database itself could not be opened; the UI shows this
    /// instead of empty charts, because nothing else can work.
    private(set) var startupError: String?

    @ObservationIgnored let store: HistoryStore?
    @ObservationIgnored let collector: Collector?

    @ObservationIgnored var rows: [SampleRow] = []
    @ObservationIgnored var baseline: SampleRow?
    @ObservationIgnored var rangeRows: [SampleRow] = []
    @ObservationIgnored var rangeBaseline: SampleRow?
    @ObservationIgnored var seriesCache: [SMARTAttribute: AttributeSeries] = [:]
    @ObservationIgnored var loadedAt = Date()
    @ObservationIgnored var loadedFrom: Int?
    @ObservationIgnored var loadedDeviceID: Int64?
    @ObservationIgnored var reloadGeneration = 0

    init() {
        SettingsKey.registerDefaults()
        range = ChartRange(
            rawValue: UserDefaults.standard.string(forKey: SettingsKey.chartRange) ?? "day"
        ) ?? .day
        do {
            let store = try HistoryStore()
            self.store = store
            collector = Collector(store: store)
        } catch {
            store = nil
            collector = nil
            startupError = String(describing: error)
        }
    }

    init(store: HistoryStore, collector: Collector?, range: ChartRange = .day) {
        self.store = store
        self.collector = collector
        self.range = range
    }

    var selectedDevice: StoredDevice? {
        devices.first { $0.id == selectedDeviceID } ?? devices.first
    }

    var databasePath: String { store?.url.path ?? "unavailable" }

    var lastSampleDescription: String {
        guard let latest else { return "never" }
        return latest.date.formatted(date: .omitted, time: .shortened)
    }

    var nextSampleDescription: String {
        guard let next = collector?.nextFireDate else { return "unscheduled" }
        return next.formatted(date: .omitted, time: .shortened)
    }
}
