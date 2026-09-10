import NVMeCore
import SwiftUI

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.menuBarMetric) private var metric = MenuBarMetric.written24h.rawValue

    /// A menu bar extra renders only `Text`, `Image` or `Label` — a stack
    /// yields an empty status item, and a plain `Label` shows the icon alone.
    var body: some View {
        Label(text, systemImage: symbol)
            .labelStyle(.titleAndIcon)
    }

    private var symbol: String {
        model.lastError == nil ? "internaldrive" : "exclamationmark.triangle"
    }

    private var text: String {
        guard let latest = model.latest else { return "—" }
        switch MenuBarMetric(rawValue: metric) ?? .written24h {
        case .written24h:
            return Format.gigabytes(model.endurance.writtenLast24hGB)
        case .temperature:
            return "\(latest.temperatureCelsius) °C"
        case .percentageUsed:
            return "\(latest.percentageUsed) %"
        }
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let device = model.selectedDevice {
                Text(device.model).disabled(true)
                Text(
                    "Written total: \(Format.terabytes(model.latest.map { _ in model.endurance.writtenTotalTB }))"
                ).disabled(true)
                Text(
                    "Written 24 h: \(Format.gigabytes(model.latest.map { _ in model.endurance.writtenLast24hGB }))"
                ).disabled(true)
                if let latest = model.latest {
                    Text("Temperature: \(latest.temperatureCelsius) °C").disabled(true)
                    Text("Wear: \(latest.percentageUsed) %").disabled(true)
                }
                Text("Last sample: \(model.lastSampleDescription)").disabled(true)
            } else if let error = model.startupError ?? model.lastError {
                Text(error).disabled(true)
            } else {
                Text("No NVMe device found").disabled(true)
            }

            Divider()

            Button("Collect now") {
                Task { await model.collectNow() }
            }
            .disabled(model.isBusy)
            Button("Statistics") {
                WindowManager.shared.showMain()
            }
            Button("Settings…") {
                WindowManager.shared.showSettings()
            }

            Divider()

            Button("Quit NVMe Monitor") {
                NSApp.terminate(nil)
            }
        }
    }
}
