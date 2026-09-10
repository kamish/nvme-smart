import Foundation

public enum AttributeKind: Sendable {
    /// A monotonically increasing counter; the interesting number is the delta.
    case cumulative
    /// An instantaneous reading; the interesting number is the level.
    case gauge
}

public enum AttributeGroup: String, CaseIterable, Sendable {
    case writes = "Writes"
    case reads = "Reads"
    case health = "Health"
    case power = "Power"
}

public enum SMARTAttribute: String, CaseIterable, Identifiable, Sendable {
    case dataUnitsWritten, dataUnitsRead, hostWriteCommands, hostReadCommands
    case percentageUsed, availableSpare, availableSpareThreshold, temperature
    case controllerBusyTime, powerOnHours, powerCycles, unsafeShutdowns
    case mediaErrors, errorLogEntries, criticalWarning

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dataUnitsWritten: "Data Written"
        case .dataUnitsRead: "Data Read"
        case .hostWriteCommands: "Host Write Commands"
        case .hostReadCommands: "Host Read Commands"
        case .percentageUsed: "Percentage Used"
        case .availableSpare: "Available Spare"
        case .availableSpareThreshold: "Available Spare Threshold"
        case .temperature: "Temperature"
        case .controllerBusyTime: "Controller Busy Time"
        case .powerOnHours: "Power On Hours"
        case .powerCycles: "Power Cycles"
        case .unsafeShutdowns: "Unsafe Shutdowns"
        case .mediaErrors: "Media Errors"
        case .errorLogEntries: "Error Log Entries"
        case .criticalWarning: "Critical Warning"
        }
    }

    public var symbol: String {
        switch self {
        case .dataUnitsWritten: "square.and.arrow.down"
        case .dataUnitsRead: "square.and.arrow.up"
        case .hostWriteCommands: "arrow.down.to.line"
        case .hostReadCommands: "arrow.up.to.line"
        case .percentageUsed: "gauge.with.dots.needle.67percent"
        case .availableSpare: "shield.lefthalf.filled"
        case .availableSpareThreshold: "shield.lefthalf.filled.badge.checkmark"
        case .temperature: "thermometer.medium"
        case .controllerBusyTime: "clock.arrow.circlepath"
        case .powerOnHours: "clock"
        case .powerCycles: "power"
        case .unsafeShutdowns: "bolt.trianglebadge.exclamationmark"
        case .mediaErrors: "exclamationmark.octagon"
        case .errorLogEntries: "list.bullet.rectangle"
        case .criticalWarning: "exclamationmark.triangle"
        }
    }

    public var kind: AttributeKind {
        switch self {
        case .percentageUsed, .availableSpare, .availableSpareThreshold, .temperature, .criticalWarning:
            .gauge
        case .dataUnitsWritten, .dataUnitsRead, .hostWriteCommands, .hostReadCommands,
            .controllerBusyTime, .powerOnHours, .powerCycles, .unsafeShutdowns,
            .mediaErrors, .errorLogEntries:
            .cumulative
        }
    }

    public var group: AttributeGroup {
        switch self {
        case .dataUnitsWritten, .hostWriteCommands, .percentageUsed, .availableSpare, .availableSpareThreshold:
            .writes
        case .dataUnitsRead, .hostReadCommands:
            .reads
        case .temperature, .mediaErrors, .errorLogEntries, .criticalWarning:
            .health
        case .controllerBusyTime, .powerOnHours, .powerCycles, .unsafeShutdowns:
            .power
        }
    }

    /// Storage column for this attribute in the `sample` table.
    public var column: String {
        switch self {
        case .dataUnitsWritten: "data_units_written"
        case .dataUnitsRead: "data_units_read"
        case .hostWriteCommands: "host_write_commands"
        case .hostReadCommands: "host_read_commands"
        case .percentageUsed: "percentage_used"
        case .availableSpare: "available_spare"
        case .availableSpareThreshold: "available_spare_threshold"
        case .temperature: "temperature_kelvin"
        case .controllerBusyTime: "controller_busy_time"
        case .powerOnHours: "power_on_hours"
        case .powerCycles: "power_cycles"
        case .unsafeShutdowns: "unsafe_shutdowns"
        case .mediaErrors: "media_errors"
        case .errorLogEntries: "error_log_entries"
        case .criticalWarning: "critical_warning"
        }
    }

    /// `SampleRow` field holding this attribute's stored counter.
    public var field: WritableKeyPath<SampleRow, Int64> {
        switch self {
        case .dataUnitsWritten: \.dataUnitsWritten
        case .dataUnitsRead: \.dataUnitsRead
        case .hostWriteCommands: \.hostWriteCommands
        case .hostReadCommands: \.hostReadCommands
        case .percentageUsed: \.percentageUsed
        case .availableSpare: \.availableSpare
        case .availableSpareThreshold: \.availableSpareThreshold
        case .temperature: \.temperatureKelvin
        case .controllerBusyTime: \.controllerBusyTime
        case .powerOnHours: \.powerOnHours
        case .powerCycles: \.powerCycles
        case .unsafeShutdowns: \.unsafeShutdowns
        case .mediaErrors: \.mediaErrors
        case .errorLogEntries: \.errorLogEntries
        case .criticalWarning: \.criticalWarning
        }
    }

    /// Subtracted on read. Temperature is the one attribute stored in a
    /// different unit than it is displayed in (kelvin on disk, celsius on screen).
    public var storedOffset: Int64 { self == .temperature ? 273 : 0 }

    /// Raw stored counter for this attribute, in display units.
    public func raw(_ row: SampleRow) -> Int64 { row[keyPath: field] - storedOffset }

    /// Multiplier applied to per-bucket deltas.
    public var deltaScale: Double {
        switch self {
        case .dataUnitsWritten, .dataUnitsRead: gbPerDataUnit
        case .hostWriteCommands, .hostReadCommands: 1e-6
        default: 1
        }
    }

    /// Multiplier applied to absolute levels and totals.
    public var totalScale: Double {
        switch self {
        case .dataUnitsWritten, .dataUnitsRead: tbPerDataUnit
        case .hostWriteCommands, .hostReadCommands: 1e-6
        case .controllerBusyTime: 1.0 / 60.0
        default: 1
        }
    }

    public var deltaUnit: String {
        switch self {
        case .dataUnitsWritten, .dataUnitsRead: "GB"
        case .hostWriteCommands, .hostReadCommands: "M cmds"
        case .controllerBusyTime: "min"
        case .powerOnHours: "h"
        case .temperature: "°C"
        case .percentageUsed, .availableSpare, .availableSpareThreshold: "%"
        default: "count"
        }
    }

    public var totalUnit: String {
        switch self {
        case .dataUnitsWritten, .dataUnitsRead: "TB"
        case .hostWriteCommands, .hostReadCommands: "M cmds"
        case .controllerBusyTime, .powerOnHours: "h"
        case .temperature: "°C"
        case .percentageUsed, .availableSpare, .availableSpareThreshold: "%"
        case .criticalWarning: "bitmask"
        default: "count"
        }
    }

    /// Digits used when formatting values of this attribute.
    public var fractionDigits: Int {
        switch self {
        case .dataUnitsWritten, .dataUnitsRead: 2
        case .hostWriteCommands, .hostReadCommands, .controllerBusyTime: 2
        default: 0
        }
    }

    public func formattedDelta(_ value: Double) -> String {
        "\(format(value, digits: fractionDigits)) \(deltaUnit)"
    }

    public func formattedTotal(_ value: Double) -> String {
        if self == .criticalWarning {
            return String(format: "0x%02x", Int(value))
        }
        return "\(format(value, digits: fractionDigits)) \(totalUnit)"
    }

    private func format(_ value: Double, digits: Int) -> String {
        String(format: "%.\(digits)f", value)
    }

    public static func grouped() -> [(group: AttributeGroup, attributes: [SMARTAttribute])] {
        AttributeGroup.allCases.map { group in
            (group, allCases.filter { $0.group == group })
        }
    }
}

/// Decodes the NVMe critical warning bitmask (log page 02h, byte 0).
public func criticalWarningFlags(_ mask: Int64) -> [String] {
    let flags: [(Int64, String)] = [
        (0x01, "Spare below threshold"),
        (0x02, "Temperature out of range"),
        (0x04, "Reliability degraded"),
        (0x08, "Media in read-only mode"),
        (0x10, "Volatile memory backup failed"),
        (0x20, "Persistent memory region read-only")
    ]
    return flags.filter { mask & $0.0 != 0 }.map(\.1)
}

public enum ChartRange: String, CaseIterable, Identifiable, Sendable {
    case day, week, month, year

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .day: "Day"
        case .week: "Week"
        case .month: "Month"
        case .year: "Year"
        }
    }

    public var duration: TimeInterval {
        switch self {
        case .day: 24 * 3600
        case .week: 7 * 24 * 3600
        case .month: 30 * 24 * 3600
        case .year: 365 * 24 * 3600
        }
    }

    /// Calendar span of the bucket that contains `date`, anchored to the local
    /// clock: a column has to start at local midnight or on a local hour, not at
    /// a multiple of epoch seconds, which lands mid-day in most time zones.
    ///
    /// A span is returned instead of a fixed width because local days and weeks
    /// are 23 or 25 hours long across a daylight-saving change.
    public func bucketInterval(containing date: Date, calendar: Calendar) -> DateInterval {
        switch self {
        case .day:
            calendar.dateInterval(of: .hour, for: date) ?? Self.epochInterval(3600, date)
        case .week:
            // Quarter-day slots inside the local day. The last slot is short or
            // long exactly when the day itself is.
            Self.quarterDay(containing: date, calendar: calendar)
        case .month:
            calendar.dateInterval(of: .day, for: date) ?? Self.epochInterval(86400, date)
        case .year:
            calendar.dateInterval(of: .weekOfYear, for: date) ?? Self.epochInterval(604800, date)
        }
    }

    private static func quarterDay(containing date: Date, calendar: Calendar) -> DateInterval {
        let dayStart = calendar.startOfDay(for: date)
        guard
            let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart),
            nextDay > dayStart
        else {
            return epochInterval(21600, date)
        }

        var boundaries = [dayStart, nextDay]
        for hour in [6, 12, 18] {
            if let boundary = calendar.date(
                bySettingHour: hour,
                minute: 0,
                second: 0,
                of: dayStart,
                matchingPolicy: .nextTime,
                repeatedTimePolicy: .first,
                direction: .forward
            ), boundary > dayStart, boundary < nextDay {
                boundaries.append(boundary)
            }
        }
        boundaries = Array(Set(boundaries)).sorted()
        for (start, end) in zip(boundaries, boundaries.dropFirst()) where date >= start && date < end {
            return DateInterval(start: start, end: end)
        }
        return epochInterval(21600, date)
    }

    /// Only reachable if a calendar cannot produce the unit's interval.
    private static func epochInterval(_ seconds: TimeInterval, _ date: Date) -> DateInterval {
        let start = (date.timeIntervalSince1970 / seconds).rounded(.down) * seconds
        return DateInterval(start: Date(timeIntervalSince1970: start), duration: seconds)
    }

    public var bucketName: String {
        switch self {
        case .day: "hour"
        case .week: "6 hours"
        case .month: "day"
        case .year: "week"
        }
    }

    public var axisFormat: Date.FormatStyle {
        switch self {
        case .day: .dateTime.hour()
        case .week: .dateTime.weekday().hour()
        case .month: .dateTime.month().day()
        case .year: .dateTime.month()
        }
    }

    /// Axis tick spacing, chosen so labels stay readable at each width.
    public var axisStride: (component: Calendar.Component, count: Int) {
        switch self {
        case .day: (.hour, 3)
        case .week: (.day, 1)
        case .month: (.day, 5)
        case .year: (.month, 1)
        }
    }
}
