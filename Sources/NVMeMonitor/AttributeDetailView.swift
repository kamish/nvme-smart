import Charts
import NVMeCore
import SwiftUI

struct AttributeDetailView: View {
    @Environment(AppModel.self) private var model
    let attribute: SMARTAttribute

    @State private var deltaSelection: Date?
    @State private var levelSelection: Date?
    @State private var gaugeSelection: Date?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if attribute.kind == .cumulative {
                    deltaChart
                    levelChart
                } else {
                    gaugeChart
                }
                footer
            }
            .padding(20)
        }
        .onChange(of: model.range) {
            resetChartSelections()
        }
        .onChange(of: model.selectedDeviceID) {
            resetChartSelections()
        }
        .onChange(of: attribute) {
            resetChartSelections()
        }
    }

    private var series: AttributeSeries { model.series(for: attribute) }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(attribute.title, systemImage: attribute.symbol)
                .font(.title2)
                .fontWeight(.semibold)
            Text(
                attribute.kind == .cumulative
                    ? "Cumulative counter · showing change per \(model.range.bucketName)"
                    : "Instantaneous reading · showing average per \(model.range.bucketName)"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var deltaChart: some View {
        ChartCard(
            title: "Change per \(model.range.bucketName)",
            subtitle: series.points.isEmpty
                ? "No samples in selected range"
                : "\(attribute.formattedDelta(series.rangeDelta)) over the selected range",
            series: series,
            range: model.range,
            nextSample: model.nextSampleDescription
        ) { points, range in
            DeltaChart(
                attribute: attribute, points: points, range: range,
                tint: .accentColor, selection: $deltaSelection
            )
        }
    }

    private var levelChart: some View {
        ChartCard(
            title: "Total",
            subtitle: series.currentLevel.map {
                "Counter value, \(attribute.formattedTotal($0)) now"
            } ?? "No samples in selected range",
            series: series,
            range: model.range,
            nextSample: model.nextSampleDescription
        ) { points, range in
            LevelChart(
                attribute: attribute, points: points, range: range,
                tint: .purple, selection: $levelSelection
            )
        }
    }

    private var gaugeChart: some View {
        ChartCard(
            title: "Level per \(model.range.bucketName)",
            subtitle: "Average with min/max band",
            series: series,
            range: model.range,
            nextSample: model.nextSampleDescription
        ) { points, range in
            GaugeChart(
                attribute: attribute, points: points, range: range,
                tint: .accentColor, selection: $gaugeSelection
            )
        }
    }

    private var footer: some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(minimum: 0), spacing: 12),
                count: attribute.kind == .cumulative ? 6 : 5
            ),
            spacing: 12
        ) {
            StatCard(
                title: "Current",
                value: optional(series.currentLevel),
                minimumHeight: 82
            )
            StatCard(title: "Minimum", value: optional(series.minLevel), minimumHeight: 82)
            StatCard(title: "Maximum", value: optional(series.maxLevel), minimumHeight: 82)
            StatCard(title: "Average", value: optional(series.averageLevel), minimumHeight: 82)
            if attribute.kind == .cumulative {
                StatCard(
                    title: "Change in range",
                    value: series.points.isEmpty ? Format.dash : attribute.formattedDelta(series.rangeDelta),
                    minimumHeight: 82
                )
            }
            StatCard(
                title: "Samples",
                value: "\(series.points.reduce(0) { $0 + $1.sampleCount })",
                minimumHeight: 82
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func optional(_ value: Double?) -> String {
        guard let value else { return Format.dash }
        return attribute.formattedTotal(value)
    }

    private func resetChartSelections() {
        deltaSelection = nil
        levelSelection = nil
        gaugeSelection = nil
    }
}
