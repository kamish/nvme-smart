import Foundation
import os

private let clampLog = OSLog(subsystem: "com.local.nvmemonitor", category: "store")
private let clampWarned = OSAllocatedUnfairLock(initialState: false)

/// Converts a 128-bit counter to the signed 64-bit value SQLite stores.
/// Unreachable in practice: 2^63 data units is ~4.7 ZB written.
public func saturatingInt64(_ value: UInt128) -> Int64 {
    guard value > UInt128(Int64.max) else { return Int64(value) }
    clampWarned.withLock { warned in
        if !warned {
            warned = true
            os_log(.error, log: clampLog, "SMART counter exceeded Int64.max and was clamped")
        }
    }
    return Int64.max
}

/// One persisted sample: a timestamp plus the 15 SMART counters, in the same
/// order as `Schema.sampleFields`.
public struct SampleRow: Sendable, Equatable {
    public var ts: Int
    public var criticalWarning: Int64
    public var temperatureKelvin: Int64
    public var availableSpare: Int64
    public var availableSpareThreshold: Int64
    public var percentageUsed: Int64
    public var dataUnitsRead: Int64
    public var dataUnitsWritten: Int64
    public var hostReadCommands: Int64
    public var hostWriteCommands: Int64
    public var controllerBusyTime: Int64
    public var powerCycles: Int64
    public var powerOnHours: Int64
    public var unsafeShutdowns: Int64
    public var mediaErrors: Int64
    public var errorLogEntries: Int64

    public init(
        ts: Int,
        criticalWarning: Int64 = 0,
        temperatureKelvin: Int64 = 0,
        availableSpare: Int64 = 0,
        availableSpareThreshold: Int64 = 0,
        percentageUsed: Int64 = 0,
        dataUnitsRead: Int64 = 0,
        dataUnitsWritten: Int64 = 0,
        hostReadCommands: Int64 = 0,
        hostWriteCommands: Int64 = 0,
        controllerBusyTime: Int64 = 0,
        powerCycles: Int64 = 0,
        powerOnHours: Int64 = 0,
        unsafeShutdowns: Int64 = 0,
        mediaErrors: Int64 = 0,
        errorLogEntries: Int64 = 0
    ) {
        self.ts = ts
        self.criticalWarning = criticalWarning
        self.temperatureKelvin = temperatureKelvin
        self.availableSpare = availableSpare
        self.availableSpareThreshold = availableSpareThreshold
        self.percentageUsed = percentageUsed
        self.dataUnitsRead = dataUnitsRead
        self.dataUnitsWritten = dataUnitsWritten
        self.hostReadCommands = hostReadCommands
        self.hostWriteCommands = hostWriteCommands
        self.controllerBusyTime = controllerBusyTime
        self.powerCycles = powerCycles
        self.powerOnHours = powerOnHours
        self.unsafeShutdowns = unsafeShutdowns
        self.mediaErrors = mediaErrors
        self.errorLogEntries = errorLogEntries
    }

    /// Epoch second a sample taken at `date` is stored under.
    ///
    /// Every writer *and* every reader that turns a `Date` into a query bound
    /// must go through this. Rounding is monotone, so a sample collected at or
    /// before an instant always lands inside a window ending at that instant;
    /// mixing this rounding with truncation elsewhere hides a just-written
    /// sample from the reload that immediately follows it.
    public static func timestamp(at date: Date) -> Int {
        Int(date.timeIntervalSince1970.rounded())
    }

    public init(snapshot: SMARTSnapshot) {
        self.init(
            ts: Self.timestamp(at: snapshot.timestamp),
            criticalWarning: Int64(snapshot.criticalWarning),
            temperatureKelvin: Int64(snapshot.temperatureKelvin),
            availableSpare: Int64(snapshot.availableSpare),
            availableSpareThreshold: Int64(snapshot.availableSpareThreshold),
            percentageUsed: Int64(snapshot.percentageUsed),
            dataUnitsRead: saturatingInt64(snapshot.dataUnitsRead),
            dataUnitsWritten: saturatingInt64(snapshot.dataUnitsWritten),
            hostReadCommands: saturatingInt64(snapshot.hostReadCommands),
            hostWriteCommands: saturatingInt64(snapshot.hostWriteCommands),
            controllerBusyTime: saturatingInt64(snapshot.controllerBusyTime),
            powerCycles: saturatingInt64(snapshot.powerCycles),
            powerOnHours: saturatingInt64(snapshot.powerOnHours),
            unsafeShutdowns: saturatingInt64(snapshot.unsafeShutdowns),
            mediaErrors: saturatingInt64(snapshot.mediaErrors),
            errorLogEntries: saturatingInt64(snapshot.errorLogEntries)
        )
    }

    public var date: Date { Date(timeIntervalSince1970: Double(ts)) }
    public var temperatureCelsius: Int64 { temperatureKelvin - 273 }

    /// Counter values in `Schema.sampleFields` order.
    var values: [Int64] { Schema.sampleFields.map { self[keyPath: $0.field] } }

    /// Builds a row from counter values in `Schema.sampleFields` order.
    init(ts: Int, values: [Int64]) {
        precondition(values.count == Schema.sampleFields.count, "sample column count mismatch")
        self.init(ts: ts)
        for (index, attribute) in Schema.sampleFields.enumerated() {
            self[keyPath: attribute.field] = values[index]
        }
    }
}

public struct StoredDevice: Sendable, Hashable, Identifiable {
    public let id: Int64
    public let device: NVMeDevice
    public let firstSeen: Date
    public let lastSeen: Date

    public var serial: String? { device.serial }
    public var storageKey: String { device.storageKey }
    public var model: String { device.model }
}
