import NVMeCore
import SwiftUI

enum SidebarItem: Hashable {
    case overview
    case attribute(SMARTAttribute)

    /// Stable string form so the last-viewed page survives relaunches.
    var storageKey: String {
        switch self {
        case .overview: "overview"
        case .attribute(let attribute): attribute.rawValue
        }
    }

    init(storageKey: String) {
        if let attribute = SMARTAttribute(rawValue: storageKey) {
            self = .attribute(attribute)
        } else {
            self = .overview
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.selectedPage) private var storedPage = "overview"
    @State private var selection: SidebarItem?

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .navigationTitle("NVMe Monitor")
        .navigationSubtitle(model.selectedDevice.map { "\($0.model) · \($0.device.bsdName)" } ?? "")
        .toolbar { toolbar }
        .onAppear {
            if selection == nil { selection = SidebarItem(storageKey: storedPage) }
        }
        .onChange(of: selection) { _, new in
            if let new { storedPage = new.storageKey }
        }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            NavigationLink(value: SidebarItem.overview) {
                Label("Overview", systemImage: "chart.bar.doc.horizontal")
                    .font(.callout)
            }
            ForEach(SMARTAttribute.grouped(), id: \.group) { entry in
                Section(entry.group.rawValue) {
                    ForEach(entry.attributes) { attribute in
                        NavigationLink(value: SidebarItem.attribute(attribute)) {
                            Label(attribute.title, systemImage: attribute.symbol)
                                .font(.callout)
                        }
                    }
                }
            }
        }
        // 16 rows have to fit without scrolling; the default sidebar row is
        // taller than the text needs.
        .environment(\.defaultMinListRowHeight, 22)
        .navigationSplitViewColumnWidth(min: 220, ideal: 240)
    }

    private var detail: some View {
        VStack(spacing: 0) {
            if let error = model.startupError {
                Banner(text: error, kind: .fatal)
            } else if let error = model.lastError {
                Banner(text: error, kind: .warning) { model.lastError = nil }
            }

            switch selection ?? .overview {
            case .overview:
                OverviewView()
            case .attribute(let attribute):
                AttributeDetailView(attribute: attribute)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if model.devices.count > 1 {
            ToolbarItem(placement: .navigation) {
                Picker("Device", selection: Binding(
                    get: { model.selectedDeviceID ?? model.devices.first?.id },
                    set: { model.selectDevice(id: $0) }
                )) {
                    ForEach(model.devices) { device in
                        Text("\(device.model) (\(device.device.bsdName))").tag(Optional(device.id))
                    }
                }
                .pickerStyle(.menu)
            }
        }
        ToolbarItem(placement: .principal) {
            Picker("Range", selection: Binding(
                get: { model.range },
                set: { model.setRange($0) }
            )) {
                ForEach(ChartRange.allCases) { range in
                    Text(range.title).tag(range)
                }
            }
            .pickerStyle(.segmented)
        }
        // One item, not two: adjacent toolbar items share a single glass
        // background sized for the button, so a separate text item spills
        // outside the plate.
        ToolbarItem(placement: .primaryAction) {
            Button {
                Task { await model.collectNow() }
            } label: {
                Label("Last sample: \(model.lastSampleDescription)", systemImage: "arrow.clockwise")
            }
            .labelStyle(.titleAndIcon)
            .help("Collect a sample now")
            .disabled(model.isBusy)
        }
    }
}

struct Banner: View {
    enum Kind {
        case warning, fatal
    }

    let text: String
    let kind: Kind
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: kind == .fatal ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
            Text(text)
                .textSelection(.enabled)
            Spacer()
            if let dismiss {
                Button("Dismiss", action: dismiss)
                    .buttonStyle(.link)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(kind == .fatal ? Color.red.opacity(0.18) : Color.orange.opacity(0.15))
        .foregroundStyle(kind == .fatal ? Color.red : Color.orange)
    }
}
