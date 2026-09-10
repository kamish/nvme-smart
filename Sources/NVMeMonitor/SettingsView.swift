import AppKit
import NVMeCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    @AppStorage(SettingsKey.intervalMinutes) private var intervalMinutes = SettingsKey.defaultIntervalMinutes
    @AppStorage(SettingsKey.showMenuBarIcon) private var showMenuBarIcon = true
    @AppStorage(SettingsKey.menuBarMetric) private var menuBarMetric = MenuBarMetric.written24h.rawValue

    @State private var transferMessage: String?

    private static let presets = [15, 30, 60, 180, 360, 720, 1440]

    var body: some View {
        Form {
            Section("Collection") {
                Picker("Interval", selection: $intervalMinutes) {
                    ForEach(Self.presets, id: \.self) { minutes in
                        Text(Self.label(minutes)).tag(minutes)
                    }
                    if !Self.presets.contains(intervalMinutes) {
                        Text(Self.label(intervalMinutes)).tag(intervalMinutes)
                    }
                }
                Stepper(
                    "Custom interval: \(intervalMinutes) min",
                    value: $intervalMinutes,
                    in: SettingsKey.minimumIntervalMinutes...SettingsKey.maximumIntervalMinutes,
                    step: 5
                )
                HStack {
                    Text("Next sample")
                    Spacer()
                    Text(model.nextSampleDescription).foregroundStyle(.secondary)
                }
                Button("Collect now") {
                    Task { await model.collectNow() }
                }
                .disabled(model.isBusy)
                Text("Samples are only collected while NVMe Monitor is running. Missed intervals are "
                    + "collected at launch and after the Mac wakes up.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Menu bar") {
                Toggle("Show menu bar icon", isOn: $showMenuBarIcon)
                Picker("Menu bar shows", selection: $menuBarMetric) {
                    ForEach(MenuBarMetric.allCases) { metric in
                        Text(metric.title).tag(metric.rawValue)
                    }
                }
                .disabled(!showMenuBarIcon)
                Text("With the menu bar icon hidden, NVMe Monitor keeps a Dock icon so the window stays "
                    + "reachable.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Database") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.databasePath)
                            .font(.callout)
                            .textSelection(.enabled)
                            .lineLimit(2)
                        Text("\(Format.count(Int64(model.sampleCount))) samples for the selected device")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.databasePath)])
                    }
                }
                HStack {
                    Button("Export database…") { exportDatabase() }
                    Button("Export CSV…") { exportCSV() }
                    Button("Import…") { importFile() }
                }
                if let transferMessage {
                    Text(transferMessage)
                        .font(.caption)
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onChange(of: intervalMinutes) { _, new in
            model.setInterval(minutes: new)
        }
        .onChange(of: showMenuBarIcon) { _, visible in
            AppDelegate.applyActivationPolicy()
            if !visible { WindowManager.shared.showMain() }
        }
    }

    private static func label(_ minutes: Int) -> String {
        if minutes % 60 == 0 && minutes >= 60 {
            let hours = minutes / 60
            return hours == 1 ? "Every hour" : "Every \(hours) hours"
        }
        return "Every \(minutes) minutes"
    }

    // MARK: - Panels

    private func exportDatabase() {
        guard let url = savePanel(name: "nvme-history-\(Self.stamp()).sqlite", type: .database) else { return }
        Task { transferMessage = await model.exportDatabase(to: url) }
    }

    private func exportCSV() {
        guard let url = savePanel(name: "nvme-history-\(Self.stamp()).csv", type: .commaSeparatedText) else {
            return
        }
        Task { transferMessage = await model.exportCSV(to: url) }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.database, .commaSeparatedText]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a NVMe Monitor database (.sqlite) or CSV export"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { transferMessage = await model.importFile(url) }
    }

    private func savePanel(name: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    private static func stamp() -> String {
        Date().formatted(
            .verbatim(
                """
                \(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\
                \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)
                """,
                timeZone: .current,
                calendar: .current
            )
        )
    }
}

extension UTType {
    /// SQLite databases have no system UTI; declare the extension we write.
    static let database = UTType(filenameExtension: "sqlite") ?? .data
}
