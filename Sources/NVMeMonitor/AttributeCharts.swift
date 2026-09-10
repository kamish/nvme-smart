import Charts
import NVMeCore
import SwiftUI

/// The three chart shapes shared by the Overview and the attribute pages. They
/// differ only in tint and in the copy their `ChartCard` wrapper supplies.

/// Counter increase per bucket, drawn as interval rectangular columns spanning each bucket's span.
struct DeltaChart: View {
    let attribute: SMARTAttribute
    let points: [BucketPoint]
    let range: ChartRange
    let tint: Color
    let selection: Binding<Date?>

    var body: some View {
        // Interval rectangular columns preserve each bucket's calendar span; a fixed
        // calendar unit would draw one-hour columns for six-hour and weekly buckets.
        let selected = selection.wrappedValue.flatMap { points.bucket(containing: $0) }
        let chart = Chart {
            ForEach(points) { point in
                RectangleMark(
                    xStart: .value("From", point.start),
                    xEnd: .value("To", point.end),
                    yStart: .value("Baseline", 0.0),
                    yEnd: .value(attribute.deltaUnit, point.delta)
                )
                .foregroundStyle(tint)
                .cornerRadius(0)
            }
            // The rule and its tooltip are always part of the chart and are
            // only made invisible: an annotation that appears on hover reserves
            // layout space at that moment, which resizes the plot under the
            // cursor.
            if let anchor = selected ?? points.first {
                RuleMark(x: .value("Selected", anchor.center))
                    .foregroundStyle(.secondary)
                    .opacity(selected == nil ? 0 : 0.4)
                    .annotation(
                        position: .top,
                        spacing: 4,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                    ) {
                        chartTooltip(
                            date: anchor.start,
                            range: range,
                            text: attribute.formattedDelta(anchor.delta)
                        )
                            .opacity(selected == nil ? 0 : 1)
                    }
            }
        }
        .chartYAxisLabel(attribute.deltaUnit)
        .chartXAxis { rangeAxis(range) }

        chart.chartXSelection(value: selection)
    }
}

/// Absolute counter value over time.
struct LevelChart: View {
    let attribute: SMARTAttribute
    let points: [BucketPoint]
    let range: ChartRange
    let tint: Color
    let selection: Binding<Date?>
    var body: some View {
        let selected = selection.wrappedValue.flatMap { points.bucket(nearestTo: $0) }
        let chart = Chart {
            ForEach(points) { point in
                LineMark(
                    x: .value("Time", point.start),
                    y: .value(attribute.totalUnit, point.last)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(tint)
            }
            if let anchor = selected ?? points.first {
                RuleMark(x: .value("Selected", anchor.start))
                    .foregroundStyle(.secondary)
                    .opacity(selected == nil ? 0 : 0.4)
                    .annotation(
                        position: .top,
                        spacing: 4,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                    ) {
                        chartTooltip(
                            date: anchor.start,
                            range: range,
                            text: attribute.formattedTotal(anchor.last)
                        )
                            .opacity(selected == nil ? 0 : 1)
                    }
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartYAxisLabel(attribute.totalUnit)
        .chartXAxis { rangeAxis(range) }

        chart.chartXSelection(value: selection)
    }
}

/// Per-bucket average with a min/max band, for gauge attributes.
struct GaugeChart: View {
    let attribute: SMARTAttribute
    let points: [BucketPoint]
    let range: ChartRange
    let tint: Color
    let selection: Binding<Date?>

    var body: some View {
        let selected = selection.wrappedValue.flatMap { points.bucket(nearestTo: $0) }
        let chart = Chart {
            ForEach(points) { point in
                AreaMark(
                    x: .value("Time", point.start),
                    yStart: .value("Min", point.min),
                    yEnd: .value("Max", point.max)
                )
                .foregroundStyle(tint.opacity(0.18))
                LineMark(
                    x: .value("Time", point.start),
                    y: .value(attribute.totalUnit, point.avg)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(tint)
            }
            if let anchor = selected ?? points.first {
                RuleMark(x: .value("Selected", anchor.start))
                    .foregroundStyle(.secondary)
                    .opacity(selected == nil ? 0 : 0.4)
                    .annotation(
                        position: .top,
                        spacing: 4,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                    ) {
                        chartTooltip(
                            date: anchor.start,
                            range: range,
                            text: attribute.formattedTotal(anchor.avg)
                        )
                            .opacity(selected == nil ? 0 : 1)
                    }
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartYAxisLabel(attribute.totalUnit)
        .chartXAxis { rangeAxis(range) }

        chart.chartXSelection(value: selection)
    }
}

/// Fixed size on purpose: a tooltip that grew with its text would change the
/// space the chart reserves for the annotation on every hover.
///
/// Hour and 6-hour buckets need the clock time to be identifiable; day and
/// week buckets start at local midnight, where a "00:00" is only noise.
func chartTooltip(date: Date, range: ChartRange, text: String) -> some View {
    let label = switch range {
    case .day, .week: date.formatted(date: .abbreviated, time: .shortened)
    case .month, .year: date.formatted(date: .abbreviated, time: .omitted)
    }
    return VStack(alignment: .leading, spacing: 2) {
        Text(label)
            .font(.caption2)
            .foregroundStyle(.secondary)
        Text(text)
            .font(.callout)
            .fontWeight(.semibold)
            .monospacedDigit()
    }
    .lineLimit(1)
    .frame(width: 158, alignment: .leading)
    .padding(6)
    .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 6))
}
