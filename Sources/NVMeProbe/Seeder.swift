import Foundation
import NVMeCore

/// Generates realistic synthetic history so every chart range has data.
///
/// Rows are generated *backwards* from `final`, so the newest synthetic sample
/// carries the device's real current counters and a live sample appended later
/// continues the curve instead of producing a spike.
enum Seeder {
    static let gigabytesPerDay = 8.0

    static func sampleCount(days: Int, intervalMinutes: Int) throws -> Int {
        guard days > 0 else { throw ProbeError.usage("--days must be positive") }
        guard intervalMinutes > 0 else { throw ProbeError.usage("--interval-minutes must be positive") }
        let totalMinutes = days.multipliedReportingOverflow(by: 24 * 60)
        guard !totalMinutes.overflow else { throw ProbeError.usage("seed duration overflow") }
        let quotient = totalMinutes.partialValue / intervalMinutes
        let remainder = totalMinutes.partialValue % intervalMinutes
        let rounded = quotient.addingReportingOverflow(remainder >= intervalMinutes - remainder ? 1 : 0)
        guard !rounded.overflow, rounded.partialValue > 0 else {
            throw ProbeError.usage("seed duration produces no samples")
        }
        guard rounded.partialValue <= 1_000_000 else {
            throw ProbeError.usage("seed would exceed 1000000 samples")
        }
        return rounded.partialValue
    }

    static func rows(
        days: Int,
        intervalMinutes: Int,
        endingAt end: Date,
        final: SampleRow
    ) throws -> [SampleRow] {
        let count = try sampleCount(days: days, intervalMinutes: intervalMinutes)
        let stepSeconds = intervalMinutes.multipliedReportingOverflow(by: 60)
        guard !stepSeconds.overflow else { throw ProbeError.usage("seed interval overflow") }
        let span = stepSeconds.partialValue.multipliedReportingOverflow(by: count - 1)
        guard !span.overflow else { throw ProbeError.usage("seed time span overflow") }
        let stepHours = Double(intervalMinutes) / 60
        let endTS = SampleRow.timestamp(at: end)
        guard !endTS.subtractingReportingOverflow(span.partialValue).overflow else {
            throw ProbeError.usage("seed time span overflow")
        }

        // Chronological timestamps and the write delta that led into each one.
        var timestamps: [Int] = []
        var writeDeltaUnits: [Int64] = []
        timestamps.reserveCapacity(count)
        writeDeltaUnits.reserveCapacity(count)

        for index in 0..<count {
            let offset = stepSeconds.partialValue * (count - 1 - index)
            let ts = endTS - offset
            timestamps.append(ts)
            let gb = gigabytesPerDay / 24 * stepHours * diurnalFactor(ts: ts)
            guard
                let delta = Int64(exactly: (gb / gbPerDataUnit).rounded()),
                delta <= Int64.max / 192
            else {
                throw ProbeError.usage("seed interval is too large")
            }
            writeDeltaUnits.append(delta)
        }

        var rows = Array(repeating: final, count: count)
        rows[count - 1].ts = timestamps[count - 1]

        for index in stride(from: count - 2, through: 0, by: -1) {
            let next = rows[index + 1]
            let writeDelta = writeDeltaUnits[index + 1]
            var row = next
            row.ts = timestamps[index]
            row.dataUnitsWritten = max(0, next.dataUnitsWritten - writeDelta)
            row.dataUnitsRead = max(0, next.dataUnitsRead - writeDelta * 3)
            row.hostWriteCommands = max(0, next.hostWriteCommands - writeDelta * 64)
            row.hostReadCommands = max(0, next.hostReadCommands - writeDelta * 192)
            row.controllerBusyTime = max(0, next.controllerBusyTime - Int64(stepHours.rounded(.up)))
            row.powerOnHours = max(0, next.powerOnHours - Int64(stepHours.rounded()))
            // One power cycle per simulated day.
            row.powerCycles = max(0, final.powerCycles - Int64((Double(count - 1 - index) * stepHours / 24).rounded()))
            row.temperatureKelvin = Int64((273 + 35 + 15 * (diurnalFactor(ts: timestamps[index]) - 0.5)).rounded())
            rows[index] = row
        }

        // Wear ramps up to the device's current value over the whole span.
        let wearSpan = min(Int64(3), final.percentageUsed)
        for index in 0..<count {
            let progress = Double(index) / Double(max(count - 1, 1))
            rows[index].percentageUsed = final.percentageUsed - wearSpan + Int64((Double(wearSpan) * progress).rounded())
            rows[index].temperatureKelvin = Int64(
                (273 + 35 + 15 * (diurnalFactor(ts: rows[index].ts) - 0.5)).rounded()
            )
        }
        return rows
    }

    /// 1 + 0.5 * sin(2π * hourOfDay / 24) — busier during the day.
    private static func diurnalFactor(ts: Int) -> Double {
        let hourOfDay = Double((ts % 86400)) / 3600
        return 1 + 0.5 * sin(2 * Double.pi * hourOfDay / 24)
    }

    /// Fallback ending counters when no real device is available.
    static let syntheticFinal = SampleRow(
        ts: 0,
        criticalWarning: 0,
        temperatureKelvin: 309,
        availableSpare: 100,
        availableSpareThreshold: 10,
        percentageUsed: 3,
        dataUnitsRead: 40_000_000,
        dataUnitsWritten: 53_164_994,
        hostReadCommands: 1_200_000_000,
        hostWriteCommands: 800_000_000,
        controllerBusyTime: 30_000,
        powerCycles: 900,
        powerOnHours: 9_600,
        unsafeShutdowns: 12,
        mediaErrors: 0,
        errorLogEntries: 0
    )
}
