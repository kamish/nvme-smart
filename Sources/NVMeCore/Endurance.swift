import Foundation

/// Headline write/endurance numbers shown on the Overview page and in the tray.
public struct EnduranceEstimate: Sendable {
    public let writtenTotalTB: Double
    public let writtenLast24hGB: Double
    public let writtenLast7dGB: Double
    public let writtenLast30dGB: Double
    /// nil until at least 6 h of history exists — anything shorter extrapolates noise.
    public let gbPerDay: Double?
    /// Total endurance implied by wear: written / (percentageUsed / 100).
    public let enduranceTB: Double?
    public let remainingTB: Double?
    public let yearsRemaining: Double?
    public let temperatureMin24h: Double?
    public let temperatureMax24h: Double?

    public static let unavailable = EnduranceEstimate(
        writtenTotalTB: 0, writtenLast24hGB: 0, writtenLast7dGB: 0, writtenLast30dGB: 0,
        gbPerDay: nil, enduranceTB: nil, remainingTB: nil, yearsRemaining: nil,
        temperatureMin24h: nil, temperatureMax24h: nil
    )
}

public enum EnduranceCalculator {
    /// `rows` should cover at least the trailing 30 days for the windowed
    /// numbers to be complete; shorter history simply yields smaller sums.
    public static func estimate(
        rows: [SampleRow],
        baseline: SampleRow?,
        latest: SampleRow,
        now: Date = Date()
    ) -> EnduranceEstimate {
        let day = 24.0 * 3600
        let written24h = SeriesBuilder.trailingDelta(
            rows: rows, baseline: baseline, attribute: .dataUnitsWritten, seconds: day, now: now
        )
        let written7d = SeriesBuilder.trailingDelta(
            rows: rows, baseline: baseline, attribute: .dataUnitsWritten, seconds: 7 * day, now: now
        )
        let written30d = SeriesBuilder.trailingDelta(
            rows: rows, baseline: baseline, attribute: .dataUnitsWritten, seconds: 30 * day, now: now
        )

        let writtenTotalTB = Double(latest.dataUnitsWritten) * tbPerDataUnit

        var gbPerDay: Double?
        if let first = rows.first, let last = rows.last {
            let span = Double(last.ts - first.ts)
            if span >= 6 * 3600 {
                let spanDelta = SeriesBuilder.trailingDelta(
                    rows: rows, baseline: nil, attribute: .dataUnitsWritten,
                    seconds: span, now: last.date
                )
                gbPerDay = spanDelta / (span / day)
            }
        }

        var enduranceTB: Double?
        var remainingTB: Double?
        var yearsRemaining: Double?
        if latest.percentageUsed > 0 {
            let endurance = writtenTotalTB / (Double(latest.percentageUsed) / 100.0)
            enduranceTB = endurance
            let remaining = Swift.max(0, endurance - writtenTotalTB)
            remainingTB = remaining
            if let gbPerDay, gbPerDay > 0 {
                yearsRemaining = remaining / (gbPerDay / 1000.0 * 365.0)
            }
        }

        let temperatureCutoff = SampleRow.timestamp(at: now.addingTimeInterval(-day))
        let temperatureUpperBound = SampleRow.timestamp(at: now)
        var temperatureMin: Double?
        var temperatureMax: Double?
        for row in rows {
            if row.ts < temperatureCutoff { continue }
            if row.ts > temperatureUpperBound { break }
            let temperature = Double(row.temperatureCelsius)
            temperatureMin = temperatureMin.map { Swift.min($0, temperature) } ?? temperature
            temperatureMax = temperatureMax.map { Swift.max($0, temperature) } ?? temperature
        }
        return EnduranceEstimate(
            writtenTotalTB: writtenTotalTB,
            writtenLast24hGB: written24h,
            writtenLast7dGB: written7d,
            writtenLast30dGB: written30d,
            gbPerDay: gbPerDay,
            enduranceTB: enduranceTB,
            remainingTB: remainingTB,
            yearsRemaining: yearsRemaining,
            temperatureMin24h: temperatureMin,
            temperatureMax24h: temperatureMax
        )
    }
}
