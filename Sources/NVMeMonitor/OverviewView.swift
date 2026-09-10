import Charts
import NVMeCore
import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    @State private var writtenSelection: Date?
    @State private var cumulativeSelection: Date?
    @State private var temperatureSelection: Date?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                cards
                writtenChart
                cumulativeChart
                temperatureChart
            }
            .padding(20)
        }
        .onChange(of: model.range) {
            resetChartSelections()
        }
        .onChange(of: model.selectedDeviceID) {
            resetChartSelections()
        }
    }

    private var cards: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
            StatCard(
                title: "Written total",
                value: Format.terabytes(model.latest.map { _ in model.endurance.writtenTotalTB })
            )
            StatCard(
                title: "Written 24 h",
                value: Format.gigabytes(model.latest.map { _ in model.endurance.writtenLast24hGB })
            )
            StatCard(
                title: "Written 7 d",
                value: Format.gigabytes(model.latest.map { _ in model.endurance.writtenLast7dGB })
            )
            StatCard(
                title: "Written 30 d",
                value: Format.gigabytes(model.latest.map { _ in model.endurance.writtenLast30dGB })
            )
            StatCard(title: "Avg per day", value: Format.perDay(model.endurance.gbPerDay))
            StatCard(title: "Wear", value: Format.percent(model.latest?.percentageUsed))
            StatCard(title: "Est. endurance", value: Format.terabytes(model.endurance.enduranceTB))
            StatCard(title: "Est. life left", value: Format.years(model.endurance.yearsRemaining))
            StatCard(
                title: "Temperature",
                value: Format.celsius(model.latest?.temperatureCelsius),
                subtitle: temperatureSubtitle
            )
            StatCard(title: "Available spare", value: Format.percent(model.latest?.availableSpare))
            StatCard(
                title: "Read total",
                value: Format.terabytes(model.latest.map { Double($0.dataUnitsRead) * tbPerDataUnit })
            )
            StatCard(title: "Power on", value: powerOnValue)
            StatCard(title: "Power cycles", value: Format.count(model.latest?.powerCycles))
            StatCard(title: "Unsafe shutdowns", value: Format.count(model.latest?.unsafeShutdowns))
            StatCard(title: "Media errors", value: Format.count(model.latest?.mediaErrors))
            StatCard(title: "Critical warning", value: criticalValue, subtitle: criticalSubtitle)
        }
    }

    private var temperatureSubtitle: String? {
        guard let min = model.endurance.temperatureMin24h, let max = model.endurance.temperatureMax24h else {
            return nil
        }
        return String(format: "24 h min %.0f · max %.0f °C", min, max)
    }

    private var powerOnValue: String {
        guard let hours = model.latest?.powerOnHours else { return Format.dash }
        return "\(Format.count(hours)) h"
    }

    private var criticalValue: String {
        guard let mask = model.latest?.criticalWarning else { return Format.dash }
        return String(format: "0x%02x", mask)
    }

    private var criticalSubtitle: String? {
        guard let mask = model.latest?.criticalWarning, mask != 0 else { return nil }
        return criticalWarningFlags(mask).joined(separator: ", ")
    }

    // MARK: - Charts

    private var writtenSeries: AttributeSeries { model.series(for: .dataUnitsWritten) }

    private var writtenChart: some View {
        ChartCard(
            title: "Written per \(model.range.bucketName)",
            subtitle: writtenSeries.points.isEmpty
                ? "No samples in selected range"
                : "\(Format.gigabytes(writtenSeries.rangeDelta)) over the selected range",
            series: writtenSeries,
            range: model.range,
            nextSample: model.nextSampleDescription
        ) { points, range in
            DeltaChart(
                attribute: .dataUnitsWritten, points: points, range: range,
                tint: .accentColor, selection: $writtenSelection
            )
        }
    }

    private var cumulativeChart: some View {
        ChartCard(
            title: "Cumulative written",
            subtitle: writtenSeries.currentLevel.map {
                "Total counter value, \(Format.terabytes($0 * tbPerDataUnit)) now"
            } ?? "No samples in selected range",
            series: writtenSeries,
            range: model.range,
            nextSample: model.nextSampleDescription
        ) { points, range in
            LevelChart(
                attribute: .dataUnitsWritten, points: points, range: range,
                tint: .purple, selection: $cumulativeSelection
            )
        }
    }

    private var temperatureChart: some View {
        let series = model.series(for: .temperature)
        return ChartCard(
            title: "Temperature",
            subtitle: temperatureSubtitle ?? "average per \(model.range.bucketName)",
            series: series,
            range: model.range,
            nextSample: model.nextSampleDescription
        ) { points, range in
            GaugeChart(
                attribute: .temperature, points: points, range: range,
                tint: .orange, selection: $temperatureSelection
            )
        }
    }

    private func resetChartSelections() {
        writtenSelection = nil
        cumulativeSelection = nil
        temperatureSelection = nil
    }
}

struct StatCard: View {
    let title: String
    let value: String
    var subtitle: String?
    var minimumHeight: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3)
                .fontWeight(.semibold)
                .monospacedDigit()
            if let subtitle {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .topLeading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Wraps a chart with its title and the "still collecting" placeholder, so no
/// screen ever shows an empty plot frame.
struct ChartCard<Content: View>: View {
    let title: String
    let subtitle: String
    let series: AttributeSeries
    let range: ChartRange
    let nextSample: String
    @ViewBuilder let content: ([BucketPoint], ChartRange) -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
            if series.points.count < 2 {
                Placeholder(nextSample: nextSample)
            } else {
                content(series.points, range)
                    .frame(height: 200)
            }
            if series.resetDetected {
                Text("A counter decreased in this range; the drop is charted as zero.")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct Placeholder: View {
    let nextSample: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "hourglass")
                .font(.title2)
            Text("Collecting data — chart appears after two time buckets (next at \(nextSample))")
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 200)
    }
}

/// Shared date axis: tick spacing and label format follow the selected range.
@AxisContentBuilder
func rangeAxis(_ range: ChartRange) -> some AxisContent {
    AxisMarks(values: .stride(by: range.axisStride.component, count: range.axisStride.count)) { value in
        AxisGridLine()
        AxisTick()
        if let date = value.as(Date.self) {
            AxisValueLabel(date.formatted(range.axisFormat))
        }
    }
}
