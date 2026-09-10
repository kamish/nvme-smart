import Foundation

public struct BucketPoint: Sendable, Identifiable, Equatable {
    public let start: Date
    /// Exclusive end of the bucket's calendar span. Stored rather than derived
    /// from a fixed width because a local day or week is 23 or 25 hours long
    /// across a daylight-saving change.
    public let end: Date
    /// Scaled counter increase inside the bucket; always 0 for gauges.
    public let delta: Double
    public let avg: Double
    public let min: Double
    public let max: Double
    public let last: Double
    public let sampleCount: Int

    public var id: Date { start }
}

public extension BucketPoint {
    /// The bucket's half-open span on `DeltaChart`'s time axis. Its
    /// `RectangleMark` draws `xStart: start` through `xEnd: end`, so this is
    /// the region the cursor has to be in to be over the column.
    func contains(_ date: Date) -> Bool {
        date >= start && date < end
    }

    /// Middle of that span: where a bar chart's hover rule belongs. `start` is
    /// the column's left edge and reads as the boundary between two columns.
    var center: Date {
        start.addingTimeInterval(end.timeIntervalSince(start) / 2)
    }
}

public extension Collection where Element == BucketPoint {
    /// Column under the cursor in a bar chart.
    ///
    /// Nearest-`start` matching is wrong here: a bar spans `[start, end)`, so
    /// past a bar's midpoint the nearest start belongs to the *next* bar.
    /// Returns nil inside a gap, where `SeriesBuilder` emitted no bucket and no
    /// bar is drawn.
    func bucket(containing date: Date) -> BucketPoint? {
        first { $0.contains(date) }
    }

    /// Nearest plotted point, for line/area charts whose marks sit exactly on `start`.
    func bucket(nearestTo date: Date) -> BucketPoint? {
        self.min { abs($0.start.timeIntervalSince(date)) < abs($1.start.timeIntervalSince(date)) }
    }
}

public struct AttributeSeries: Sendable {
    public let points: [BucketPoint]
    /// Latest absolute level in the window, scaled with `totalScale`.
    public let total: Double
    /// Sum of every bucket delta, scaled with `deltaScale`.
    public let rangeDelta: Double
    /// True when a counter went backwards (device swap or firmware reset).
    public let resetDetected: Bool

    public static let empty = AttributeSeries(points: [], total: 0, rangeDelta: 0, resetDetected: false)

    public var currentLevel: Double? { points.last?.last }
    public var minLevel: Double? { points.map(\.min).min() }
    public var maxLevel: Double? { points.map(\.max).max() }
    public var averageLevel: Double? {
        guard !points.isEmpty else { return nil }
        let weighted = points.reduce(0.0) { $0 + $1.avg * Double($1.sampleCount) }
        let count = points.reduce(0) { $0 + $1.sampleCount }
        return count > 0 ? weighted / Double(count) : nil
    }
}

/// One calendar bucket under construction. Filled in ascending order:
/// `rows` is always sorted by timestamp, so a row never reopens a bucket
/// that is already closed.
private struct SeriesBucket {
    let start: Date
    let end: Date
    var delta: UInt128
    var sum: Double
    var min: Double
    var max: Double
    var last: Double
    var count: Int

    func point(scaledBy attribute: SMARTAttribute) -> BucketPoint {
        BucketPoint(
            start: start,
            end: end,
            delta: Double(delta) * attribute.deltaScale,
            avg: sum / Double(count) * attribute.totalScale,
            min: min * attribute.totalScale,
            max: max * attribute.totalScale,
            last: last * attribute.totalScale,
            sampleCount: count
        )
    }
}

public enum SeriesBuilder {
    /// Aggregates samples into buckets aligned to the local calendar.
    ///
    /// Buckets without samples are omitted so charts show a gap instead of a
    /// false zero; cumulative deltas land in the bucket of the *later* sample,
    /// and a negative delta (counter reset) contributes 0.
    public static func build(
        rows: [SampleRow],
        baseline: SampleRow?,
        attribute: SMARTAttribute,
        range: ChartRange,
        calendar: Calendar = .current
    ) -> AttributeSeries {
        guard let lastRow = rows.last else { return .empty }

        var buckets: [SeriesBucket] = []
        var resetDetected = false
        let cumulative = attribute.kind == .cumulative
        // Rows arrive in ascending timestamp order, so the calendar span only
        // has to be recomputed when a row falls outside the current bucket.
        var span = range.bucketInterval(
            containing: Date(timeIntervalSince1970: Double(rows[0].ts)), calendar: calendar
        )
        var previousRaw = baseline.map(attribute.raw)

        for row in rows {
            let date = Date(timeIntervalSince1970: Double(row.ts))
            if date < span.start || date >= span.end {
                span = range.bucketInterval(containing: date, calendar: calendar)
            }
            let stored = attribute.raw(row)
            appendSample(Double(stored), span: span, into: &buckets)
            if cumulative {
                accumulateDelta(stored, previousRaw: &previousRaw, resetDetected: &resetDetected, into: &buckets)
            }
        }

        let points = buckets.map { $0.point(scaledBy: attribute) }
        let rangeDelta = buckets.reduce(UInt128.zero) { $0 + $1.delta }
        return AttributeSeries(
            points: points,
            total: Double(attribute.raw(lastRow)) * attribute.totalScale,
            rangeDelta: Double(rangeDelta) * attribute.deltaScale,
            resetDetected: resetDetected
        )
    }

    /// Extends the bucket in progress with one more sample, opening a new
    /// bucket when `span` has moved past the one currently accumulating.
    private static func appendSample(_ value: Double, span: DateInterval, into buckets: inout [SeriesBucket]) {
        if buckets.last?.start != span.start {
            buckets.append(
                SeriesBucket(
                    start: span.start, end: span.end, delta: 0,
                    sum: value, min: value, max: value, last: value, count: 1
                )
            )
        } else {
            let index = buckets.count - 1
            buckets[index].sum += value
            buckets[index].min = Swift.min(buckets[index].min, value)
            buckets[index].max = Swift.max(buckets[index].max, value)
            buckets[index].last = value
            buckets[index].count += 1
        }
    }

    /// Adds a cumulative counter's increase since `previousRaw` to the most
    /// recent bucket; a decrease means the counter reset and contributes 0.
    private static func accumulateDelta(
        _ stored: Int64, previousRaw: inout Int64?, resetDetected: inout Bool, into buckets: inout [SeriesBucket]
    ) {
        if let previous = previousRaw {
            if stored < previous { resetDetected = true }
            buckets[buckets.count - 1].delta += counterIncrease(from: previous, to: stored)
        }
        previousRaw = stored
    }

    /// Sum of a cumulative counter's increase over the trailing `seconds`,
    /// scaled with `deltaScale`. Used for the 24 h / 7 d / 30 d headline numbers.
    public static func trailingDelta(
        rows: [SampleRow],
        baseline: SampleRow?,
        attribute: SMARTAttribute,
        seconds: TimeInterval,
        now: Date = Date()
    ) -> Double {
        let cutoff = SampleRow.timestamp(at: now.addingTimeInterval(-seconds))
        let upperBound = SampleRow.timestamp(at: now)
        var total = UInt128.zero
        var previousRaw = baseline.map(attribute.raw)
        var hasRows = false

        for row in rows {
            let stored = attribute.raw(row)
            if row.ts < cutoff {
                previousRaw = stored
                continue
            }
            if row.ts > upperBound { break }
            hasRows = true
            if let previous = previousRaw {
                total += counterIncrease(from: previous, to: stored)
            }
            previousRaw = stored
        }
        return hasRows ? Double(total) * attribute.deltaScale : 0
    }

    private static func counterIncrease(from previous: Int64, to current: Int64) -> UInt128 {
        guard current > previous else { return 0 }
        return UInt128(Int128(current) - Int128(previous))
    }
}
