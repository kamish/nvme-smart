import Foundation
import NVMeCore

// MARK: - Aggregation

extension SelfTest {
    /// Fixed +05:30 zone for every bucketing assertion. A half-hour offset fails
    /// immediately if bucket starts are derived from epoch arithmetic instead of
    /// the local calendar.
    private static let zone = calendar(secondsFromGMT: 5 * 3600 + 1800)

    private static func calendar(secondsFromGMT: Int) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        guard let zone = TimeZone(secondsFromGMT: secondsFromGMT) else {
            fatalError("invalid fixed time zone offset \(secondsFromGMT)")
        }
        calendar.timeZone = zone
        calendar.firstWeekday = 2 // Monday
        return calendar
    }

    /// Epoch seconds of a local wall-clock time in `calendar`.
    private static func local(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0,
        in calendar: Calendar = zone
    ) -> Int {
        let components = DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute
        )
        guard let date = calendar.date(from: components) else {
            fatalError("invalid date components \(components)")
        }
        return Int(date.timeIntervalSince1970)
    }

    private static func namedCalendar(_ identifier: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        guard let zone = TimeZone(identifier: identifier) else {
            fatalError("unknown time zone identifier '\(identifier)'")
        }
        calendar.timeZone = zone
        calendar.firstWeekday = 2
        return calendar
    }

    private static func close(_ lhs: Double, _ rhs: Double, tolerance: Double = 1e-9) -> Bool {
        abs(lhs - rhs) <= tolerance * Swift.max(1, abs(rhs))
    }

    /// 14 hourly samples at +1000 units/h from local midnight in 6 h buckets:
    /// 5, 6 and 2 hourly deltas land in the three buckets.
    static func checkBucketDeltas() throws {
        let base = local(2026, 3, 10)
        let rows = (0..<14).map { index in
            SampleRow(ts: base + index * 3600, dataUnitsWritten: Int64(index) * 1000)
        }
        let series = SeriesBuilder.build(
            rows: rows, baseline: nil, attribute: .dataUnitsWritten, range: .week, calendar: zone
        )
        try expect(series.points.count == 3, "expected 3 buckets, got \(series.points.count)")
        let expected = [5000.0, 6000.0, 2000.0].map { $0 * gbPerDataUnit }
        for (index, want) in expected.enumerated() {
            try expect(
                close(series.points[index].delta, want),
                "bucket \(index) delta \(series.points[index].delta) != \(want)"
            )
        }
        try expect(!series.resetDetected, "unexpected reset")
        try expect(close(series.rangeDelta, expected.reduce(0, +)), "range delta mismatch")
    }

    /// Buckets are anchored to the local clock, not to a multiple of epoch
    /// seconds, and each one carries the span it actually covers.
    static func checkBucketAlignment() throws {
        // Every hour of a local day, from midnight.
        let base = local(2026, 3, 10)
        let rows = (0..<24).map { hour in
            SampleRow(ts: base + hour * 3600, temperatureKelvin: 300)
        }

        let hourly = SeriesBuilder.build(
            rows: rows, baseline: nil, attribute: .temperature, range: .day, calendar: zone
        ).points
        try expect(hourly.count == 24, "expected 24 hourly buckets, got \(hourly.count)")
        try expect(
            hourly[0].start == Date(timeIntervalSince1970: Double(base)),
            "hourly bucket does not start on the local hour: \(hourly[0].start)"
        )

        let quarters = SeriesBuilder.build(
            rows: rows, baseline: nil, attribute: .temperature, range: .week, calendar: zone
        ).points
        try expect(quarters.count == 4, "expected 4 six-hour buckets, got \(quarters.count)")
        for (index, point) in quarters.enumerated() {
            try expect(
                point.start == Date(timeIntervalSince1970: Double(base + index * 21600)),
                "six-hour bucket \(index) starts at \(point.start), not on a local 6 h boundary"
            )
            try expect(point.end.timeIntervalSince(point.start) == 21600, "six-hour span is wrong")
        }

        let daily = SeriesBuilder.build(
            rows: rows, baseline: nil, attribute: .temperature, range: .month, calendar: zone
        ).points
        try expect(daily.count == 1, "24 local hours must be one day bucket, got \(daily.count)")
        try expect(daily[0].start == zone.startOfDay(for: daily[0].start), "day bucket skips midnight")
        try expect(daily[0].end.timeIntervalSince(daily[0].start) == 86400, "day span is wrong")

        // A sample five minutes before local midnight belongs to the previous
        // day; UTC-aligned buckets would put both into the same column.
        let across = [
            SampleRow(ts: local(2026, 3, 10, 23, 55), temperatureKelvin: 300),
            SampleRow(ts: local(2026, 3, 11, 0, 5), temperatureKelvin: 300)
        ]
        let split = SeriesBuilder.build(
            rows: across, baseline: nil, attribute: .temperature, range: .month, calendar: zone
        ).points
        try expect(split.count == 2, "local midnight did not split the day buckets")
        try expect(split[0].end == split[1].start, "day buckets are not contiguous")

        let weekly = SeriesBuilder.build(
            rows: across, baseline: nil, attribute: .temperature, range: .year, calendar: zone
        ).points
        try expect(weekly.count == 1, "both samples are in the same local week")
        try expect(
            zone.component(.weekday, from: weekly[0].start) == zone.firstWeekday,
            "week bucket does not start on the calendar's first weekday"
        )
        try expect(weekly[0].end.timeIntervalSince(weekly[0].start) == 7 * 86400, "week span is wrong")
    }

    /// A local day that loses an hour to daylight saving is 23 hours wide, and
    /// the buckets on either side of the transition stay contiguous.
    static func checkDaylightSavingSpan() throws {
        let newYork = namedCalendar("America/New_York")
        // 2026-03-08: 02:00 local never happens.
        let rows = [
            SampleRow(ts: local(2026, 3, 7, 12, 0, in: newYork), temperatureKelvin: 300),
            SampleRow(ts: local(2026, 3, 8, 12, 0, in: newYork), temperatureKelvin: 300),
            SampleRow(ts: local(2026, 3, 9, 12, 0, in: newYork), temperatureKelvin: 300)
        ]
        let days = SeriesBuilder.build(
            rows: rows, baseline: nil, attribute: .temperature, range: .month, calendar: newYork
        ).points
        try expect(days.count == 3, "expected 3 day buckets, got \(days.count)")
        let widths = days.map { $0.end.timeIntervalSince($0.start) }
        try expect(widths == [86400, 82800, 86400], "day widths across the DST change: \(widths)")
        try expect(days[0].end == days[1].start && days[1].end == days[2].start, "day buckets have a seam")
        try expect(
            days[1].center == days[1].start.addingTimeInterval(41400),
            "hover rule is not centred in the short day"
        )
        func quarterPoints(_ year: Int, _ month: Int, _ day: Int) -> [BucketPoint] {
            let rows = [0, 6, 12, 18].map {
                SampleRow(ts: local(year, month, day, $0, in: newYork), temperatureKelvin: 300)
            }
            return SeriesBuilder.build(
                rows: rows, baseline: nil, attribute: .temperature, range: .week, calendar: newYork
            ).points
        }
        for (day, expectedWidths) in [
            (8, [18000.0, 21600, 21600, 21600]),
            (1, [25200.0, 21600, 21600, 21600])
        ] {
            let month = day == 8 ? 3 : 11
            let quarters = quarterPoints(2026, month, day)
            try expect(quarters.count == 4, "DST day \(month)-\(day) produced \(quarters.count) quarter-day buckets")
            try expect(
                quarters.map { newYork.component(.hour, from: $0.start) } == [0, 6, 12, 18],
                "quarter-day starts drifted from local clock on \(month)-\(day)"
            )
            try expect(
                quarters.map { $0.end.timeIntervalSince($0.start) } == expectedWidths,
                "quarter-day widths on \(month)-\(day): \(quarters.map { $0.end.timeIntervalSince($0.start) })"
            )
            try expect(
                zip(quarters, quarters.dropFirst()).allSatisfy { $0.end == $1.start },
                "quarter-day buckets have a seam on \(month)-\(day)"
            )
        }
    }


    /// Bar-chart hit testing: the column under the cursor is the bucket whose span
    /// contains it, never the bucket with the nearest start.
    static func checkBucketHitTest() throws {
        let base = local(2026, 3, 10)
        // Hours 0, 1 and 3: hour 2 is a gap with no bar.
        let rows = [0, 1, 3].map { hour in
            SampleRow(ts: base + hour * 3600, dataUnitsWritten: Int64(hour) * 1000)
        }
        let points = SeriesBuilder.build(
            rows: rows, baseline: nil, attribute: .dataUnitsWritten, range: .day, calendar: zone
        ).points
        try expect(points.count == 3, "expected 3 buckets, got \(points.count)")

        let origin = Date(timeIntervalSince1970: Double(base))
        func hit(_ offset: Double) -> BucketPoint? {
            points.bucket(containing: origin.addingTimeInterval(offset))
        }
        try expect(hit(0) == points[0], "left edge missed its own bucket")
        try expect(hit(3599) == points[0], "right half snapped to the next bucket")
        try expect(hit(3600) == points[1], "next bucket's left edge missed")
        try expect(hit(7230) == nil, "a gap must not report a column")
        try expect(hit(-1) == nil, "before the first bar must not report a column")
        try expect(hit(14400) == nil, "after the last bar must not report a column")

        try expect(
            points.bucket(nearestTo: origin.addingTimeInterval(3599)) == points[1],
            "line charts must still snap to the nearest plotted point"
        )
        try expect(
            points.bucket(nearestTo: origin.addingTimeInterval(1)) == points[0],
            "nearest point at the very start of the range"
        )
        try expect(
            points[0].center == origin.addingTimeInterval(1800),
            "bar centre is not the middle of the bucket"
        )
    }

    /// A counter going backwards must not produce a negative bar.
    static func checkCounterReset() throws {
        let base = local(2026, 3, 10, 9)
        let rows = [
            SampleRow(ts: base, dataUnitsWritten: 5_000),
            SampleRow(ts: base + 3600, dataUnitsWritten: 1_000)
        ]
        let series = SeriesBuilder.build(
            rows: rows, baseline: nil, attribute: .dataUnitsWritten, range: .day, calendar: zone
        )
        try expect(series.resetDetected, "reset not detected")
        let deltas = series.points.map(\.delta)
        try expect(deltas.allSatisfy { $0 == 0 }, "reset produced non-zero delta \(deltas)")
    }

    static func checkGaugeAggregation() throws {
        let base = local(2026, 3, 10, 9)
        let rows = [
            SampleRow(ts: base, temperatureKelvin: 303),
            SampleRow(ts: base + 600, temperatureKelvin: 313),
            SampleRow(ts: base + 1200, temperatureKelvin: 323)
        ]
        let series = SeriesBuilder.build(
            rows: rows, baseline: nil, attribute: .temperature, range: .day, calendar: zone
        )
        try expect(series.points.count == 1, "expected 1 bucket, got \(series.points.count)")
        let point = series.points[0]
        try expect(close(point.avg, 40), "avg \(point.avg) != 40")
        try expect(close(point.min, 30), "min \(point.min) != 30")
        try expect(close(point.max, 50), "max \(point.max) != 50")
        try expect(point.delta == 0, "gauge delta \(point.delta) != 0")
        try expect(close(series.total, 50), "total \(series.total) != 50")
    }

    /// Writes since the sample before the window belong to the first bucket.
    static func checkBaselineDelta() throws {
        let base = local(2026, 3, 10, 9)
        let baseline = SampleRow(ts: base - 1800, dataUnitsWritten: 1_000)
        let rows = [
            SampleRow(ts: base, dataUnitsWritten: 3_000),
            SampleRow(ts: base + 600, dataUnitsWritten: 4_000)
        ]
        let series = SeriesBuilder.build(
            rows: rows, baseline: baseline, attribute: .dataUnitsWritten, range: .day, calendar: zone
        )
        try expect(series.points.count == 1, "expected 1 bucket, got \(series.points.count)")
        try expect(
            close(series.points[0].delta, 3000 * gbPerDataUnit),
            "baseline delta \(series.points[0].delta) != \(3000 * gbPerDataUnit)"
        )

        let without = SeriesBuilder.build(
            rows: rows, baseline: nil, attribute: .dataUnitsWritten, range: .day, calendar: zone
        )
        try expect(
            close(without.points[0].delta, 1000 * gbPerDataUnit),
            "delta without baseline should ignore the pre-window increase"
        )
    }

    static func checkOverflowSafeDeltasAndRate() throws {
        let base = local(2026, 3, 10)
        let overflowRows = [Int64(0), .max, 0, .max].enumerated().map {
            SampleRow(ts: base + $0.offset * 3600, dataUnitsWritten: $0.element)
        }
        let overflow = SeriesBuilder.build(
            rows: overflowRows, baseline: nil, attribute: .dataUnitsWritten, range: .week, calendar: zone
        )
        let expectedRaw = UInt128(Int64.max) * UInt128(2)
        let expected = Double(expectedRaw) * gbPerDataUnit
        try expect(overflow.resetDetected, "overflow fixture did not record its reset")
        try expect(
            overflow.points.count == 1 && close(overflow.points[0].delta, expected),
            "overflow-safe bucket delta was \(overflow.points.first?.delta ?? -1), want \(expected)"
        )
        try expect(close(overflow.rangeDelta, expected), "overflow-safe range delta lost increments")

        let signed = SeriesBuilder.trailingDelta(
            rows: [
                SampleRow(ts: base, dataUnitsWritten: .min),
                SampleRow(ts: base + 1, dataUnitsWritten: .max)
            ],
            baseline: nil,
            attribute: .dataUnitsWritten,
            seconds: 60,
            now: Date(timeIntervalSince1970: Double(base + 1))
        )
        try expect(
            close(signed, Double(UInt128(Int64.max) * UInt128(2) + 1) * gbPerDataUnit),
            "signed full-range increase overflowed"
        )

        let precise = SeriesBuilder.trailingDelta(
            rows: [
                SampleRow(ts: base, dataUnitsWritten: 9_007_199_254_740_992),
                SampleRow(ts: base + 1, dataUnitsWritten: 9_007_199_254_740_993)
            ],
            baseline: nil,
            attribute: .dataUnitsWritten,
            seconds: 60,
            now: Date(timeIntervalSince1970: Double(base + 1))
        )
        try expect(close(precise, gbPerDataUnit), "delta was rounded before subtraction")

        let boundedRows = [
            SampleRow(ts: base, dataUnitsWritten: 0),
            SampleRow(ts: base + 10, dataUnitsWritten: 10),
            SampleRow(ts: base + 20, dataUnitsWritten: 30),
            SampleRow(ts: base + 30, dataUnitsWritten: 1_000)
        ]
        let bounded = SeriesBuilder.trailingDelta(
            rows: boundedRows,
            baseline: nil,
            attribute: .dataUnitsWritten,
            seconds: 10,
            now: Date(timeIntervalSince1970: Double(base + 20))
        )
        try expect(close(bounded, 30 * gbPerDataUnit), "trailing delta ignored timestamp bounds")
        try expect(
            SeriesBuilder.trailingDelta(
                rows: boundedRows, baseline: nil, attribute: .dataUnitsWritten, seconds: 1,
                now: Date(timeIntervalSince1970: Double(base + 100))
            ) == 0,
            "empty trailing window produced a delta"
        )

        let first = SampleRow(ts: base, dataUnitsWritten: 1_000)
        let last = SampleRow(ts: base + 21_600, dataUnitsWritten: 1_600)
        let estimate = EnduranceCalculator.estimate(
            rows: [first, last],
            baseline: SampleRow(ts: base - 3_600, dataUnitsWritten: 0),
            latest: last,
            now: last.date
        )
        try expect(
            estimate.gbPerDay.map { close($0, 1.2288) } == true,
            "rate uses a numerator outside its time span: \(String(describing: estimate.gbPerDay))"
        )
        try expect(
            close(estimate.writtenLast24hGB, 1_600 * gbPerDataUnit),
            "headline totals no longer include the baseline"
        )
    }
}
