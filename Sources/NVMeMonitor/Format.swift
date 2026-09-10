import Foundation

enum Format {
    static let dash = "—"

    static func gigabytes(_ value: Double?) -> String {
        guard let value else { return dash }
        return String(format: "%.1f GB", value)
    }

    static func terabytes(_ value: Double?) -> String {
        guard let value else { return dash }
        return String(format: "%.2f TB", value)
    }

    static func perDay(_ value: Double?) -> String {
        guard let value else { return dash }
        return String(format: "%.1f GB/day", value)
    }

    static func years(_ value: Double?) -> String {
        guard let value else { return dash }
        if value >= 100 { return "100+ years" }
        return String(format: "%.1f years", value)
    }

    static func percent(_ value: Int64?) -> String {
        guard let value else { return dash }
        return "\(value) %"
    }

    /// The UI is English-only, so counts use English grouping regardless of the
    /// system locale (which would otherwise render 9600 as "9 600").
    static func count(_ value: Int64?) -> String {
        guard let value else { return dash }
        return value.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    static func celsius(_ value: Int64?) -> String {
        guard let value else { return dash }
        return "\(value) °C"
    }
}
