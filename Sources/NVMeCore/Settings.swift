import Foundation

public enum SettingsKey {
    public static let intervalMinutes = "collectionIntervalMinutes"
    public static let showMenuBarIcon = "showMenuBarIcon"
    public static let menuBarMetric = "menuBarMetric"
    public static let chartRange = "chartRange"
    public static let selectedDeviceKey = "selectedDeviceStorageKey"
    public static let hasLaunchedBefore = "hasLaunchedBefore"
    /// Sidebar page: "overview" or a `SMARTAttribute` raw value.
    public static let selectedPage = "selectedPage"

    public static let defaultIntervalMinutes = 60
    public static let minimumIntervalMinutes = 5
    public static let maximumIntervalMinutes = 1440

    public static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            intervalMinutes: defaultIntervalMinutes,
            showMenuBarIcon: true,
            menuBarMetric: MenuBarMetric.written24h.rawValue,
            chartRange: ChartRange.day.rawValue,
            selectedDeviceKey: "",
            hasLaunchedBefore: false,
            selectedPage: "overview"
        ])
    }

    public static func clampedInterval(_ minutes: Int) -> Int {
        Swift.min(Swift.max(minutes, minimumIntervalMinutes), maximumIntervalMinutes)
    }
}

public enum MenuBarMetric: String, CaseIterable, Identifiable, Sendable {
    case written24h, temperature, percentageUsed

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .written24h: "Written (24 h)"
        case .temperature: "Temperature"
        case .percentageUsed: "Wear"
        }
    }
}
