import CoreLocation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

@Observable final class SettingsModel: NSObject, CLLocationManagerDelegate {
    let monitor: Monitor
    let router: RouterMonitor
    @ObservationIgnored let openHelp: () -> Void
    var networks: [UsageStore.Network] = []
    var connected: Set<String> = []
    var selection: String?
    var historyNetwork: String? // nil = all
    var byCycle = false
    var dayRows: [UsageStore.DayRow] = [] // loaded only when History is shown
    var mode = Prefs.mode { didSet { if Prefs.mode != mode { Prefs.mode = mode } } }
    var bits = Prefs.bits { didSet { if Prefs.bits != bits { Prefs.bits = bits } } }
    var reading = DisplayMode.Reading() // live values for the preview, refreshed by the monitor's tick
    var location = CLLocationManager().authorizationStatus
    var loginStatus = SMAppService.mainApp.status
    @ObservationIgnored private var locationManager: CLLocationManager?

    var store: UsageStore { monitor.store }

    init(monitor: Monitor, router: RouterMonitor, openHelp: @escaping () -> Void) {
        self.monitor = monitor
        self.router = router
        self.openHelp = openHelp
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(prefsChanged), name: Prefs.changed, object: nil)
        reload()
        tick()
    }

    @objc private func prefsChanged() { mode = Prefs.mode; bits = Prefs.bits }

    func tick() {
        let today = monitor.macToday()
        reading = .init(down: monitor.downRate, up: monitor.upRate, todayRx: today.rx, todayTx: today.tx,
                        cycle: monitor.activeNetworks.filter { !$0.isRouter }.reduce(0) { let c = store.cycleUsage($1.id); return $0 + c.rx + c.tx })
        let now = Set(monitor.activeNetworks.map(\.id))
        if now != connected { connected = now }
    }

    func reload() {
        networks = store.networks.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if selection.flatMap({ store.networks[$0] }) == nil { selection = networks.first?.id }
        if historyNetwork.flatMap({ store.networks[$0] }) == nil { historyNetwork = nil }
        connected = Set(monitor.activeNetworks.map(\.id))
        loginStatus = SMAppService.mainApp.status
    }

    func reloadHistory() { dayRows = store.days(network: historyNetwork) }

    /// Table rows: days, or days folded into each network's billing cycles (row day = cycle start).
    var rows: [UsageStore.DayRow] {
        guard byCycle else { return dayRows }
        var sums: [String: UsageStore.DayRow] = [:]
        for r in dayRows {
            let reset = store.networks[r.networkID]?.resetDay ?? 1
            let start = Day(r.day).map { Cycle.start(of: $0, resetDay: reset).string } ?? r.day
            let old = sums[start + r.networkID]
            sums[start + r.networkID] = .init(day: start, networkID: r.networkID, network: r.network, kind: r.kind,
                                              rx: r.rx + (old?.rx ?? 0), tx: r.tx + (old?.tx ?? 0))
        }
        return sums.values.sorted { ($0.day, $0.network) > ($1.day, $1.network) }
    }

    func save(_ n: UsageStore.Network) {
        store.update(n)
        if n.capBytes > 0 { UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in } }
        monitor.onTick?()
        reload()
    }

    func merge(_ from: String, into: String) { store.merge(from, into: into); monitor.reloadNetworks(); reload() }
    func delete(_ id: String) { store.delete(id); monitor.reloadNetworks(); reload() }
    func clearHistory() { monitor.clearHistory(); reloadHistory() }

    func setLaunchAtLogin(_ on: Bool) {
        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
        catch { NSLog("NetMeter: login item: %@", error.localizedDescription) }
        loginStatus = SMAppService.mainApp.status
    }

    /// macOS only shows the prompt while the app is active with a visible window, which is the case here.
    func requestLocation() {
        let m = CLLocationManager()
        m.delegate = self
        locationManager = m
        m.requestWhenInUseAuthorization()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        location = manager.authorizationStatus
        monitor.reloadNetworks()
        reload()
    }

    /// Exports the daily rows the History pane is showing (one network, or all).
    func exportCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        let scope = historyNetwork.flatMap { store.networks[$0]?.name } ?? "all networks"
        panel.nameFieldStringValue = "NetMeter usage, \(scope), \(Day.today().string).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let rows = store.days(network: historyNetwork).sorted { ($0.day, $0.network) < ($1.day, $1.network) }
        let csv = CSV.document([["date", "network", "type", "download_bytes", "upload_bytes", "total_bytes"]]
            + rows.map { [$0.day, $0.network, $0.kind, String($0.rx), String($0.tx), String($0.rx + $0.tx)] })
        do { try Data(csv.utf8).write(to: url, options: .atomic) }
        catch { NSAlert(error: error).runModal() }
    }
}

// MARK: Window

/// Native Settings window: toolbar panes, title follows the pane, last pane remembered,
/// no minimize or zoom. Released on close so idle memory returns to the AppKit-only baseline.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    enum Pane: String, CaseIterable {
        case general, networks, history, router

        var title: String {
            switch self {
            case .general: String(localized: "General")
            case .networks: String(localized: "Networks")
            case .history: String(localized: "History")
            case .router: String(localized: "Router")
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .networks: "network"
            case .history: "chart.bar.xaxis"
            case .router: "wifi.router"
            }
        }
    }

    private final class Panes: NSTabViewController {
        override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
            super.tabView(tabView, didSelect: item)
            UserDefaults.standard.set(item?.identifier as? String, forKey: "settingsPane")
        }
    }

    let model: SettingsModel
    var onClose: (() -> Void)?
    private let panes = Panes()

    init(model: SettingsModel) {
        self.model = model
        // Read before adding tabs: adding the first one selects it, which saves "general".
        let saved = Pane(rawValue: UserDefaults.standard.string(forKey: "settingsPane") ?? "") ?? .general
        panes.tabStyle = .toolbar
        panes.canPropagateSelectedChildViewControllerTitle = true
        for pane in Pane.allCases {
            let view: AnyView = switch pane {
            case .general: AnyView(GeneralPane(model: model))
            case .networks: AnyView(NetworksPane(model: model))
            case .history: AnyView(HistoryPane(model: model))
            case .router: AnyView(RouterPane(model: model, router: model.router))
            }
            let host = NSHostingController(rootView: view.frame(width: 660, height: 480))
            host.sizingOptions = [.preferredContentSize]
            host.title = pane.title
            let item = NSTabViewItem(viewController: host)
            item.identifier = pane.rawValue
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: nil)
            panes.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: panes)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        show(saved)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ pane: Pane) { panes.selectedTabViewItemIndex = Pane.allCases.firstIndex(of: pane)! }

    func windowWillClose(_ notification: Notification) { onClose?() }
}

// MARK: General

struct StatusPreview: NSViewRepresentable {
    let mode: DisplayMode, bits: Bool, reading: DisplayMode.Reading

    func makeNSView(context: Context) -> NSTextField { NSTextField(labelWithString: "") }

    func updateNSView(_ field: NSTextField, context: Context) {
        field.attributedStringValue = StatusItemController.attributed(mode.text(reading, bits: bits), mode: mode)
    }
}

private struct GeneralPane: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section("Menu Bar") {
                Picker("Display", selection: $model.mode) {
                    Section("Speed") { ForEach([DisplayMode.stacked, .line, .combined], id: \.self) { Text($0.title).tag($0) } }
                    Section("Today") { ForEach([DisplayMode.today, .todayDown, .todayUp], id: \.self) { Text($0.title).tag($0) } }
                    Section("Billing Cycle") { Text(DisplayMode.total.title).tag(DisplayMode.total) }
                }
                Picker("Speed units", selection: $model.bits) {
                    Text("Bytes per second").tag(false)
                    Text("Bits per second").tag(true)
                }
                .pickerStyle(.segmented)
                LabeledContent("Preview") {
                    StatusPreview(mode: model.mode, bits: model.bits, reading: model.reading)
                        .fixedSize()
                        .padding(.horizontal, 8).frame(height: 24)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                }
                Text("Option-click the meter to switch between speed and usage. Shift-click to switch between bits and bytes. Today's usage counts this Mac only; the billing cycle total adds up the networks the Mac is on now.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Startup") {
                Toggle("Open at login", isOn: Binding(get: { model.loginStatus == .enabled }, set: { model.setLaunchAtLogin($0) }))
                if model.loginStatus == .requiresApproval {
                    Button("Approve in Login Items Settings…") { SMAppService.openSystemSettingsLoginItems() }
                }
            }

            Section("Wi-Fi Names") {
                switch model.location {
                case .notDetermined: Button("Allow Wi-Fi Names…") { model.requestLocation() }
                case .denied, .restricted:
                    Button("Open Location Services Settings…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
                    }
                default: LabeledContent("Location access", value: String(localized: "Allowed"))
                }
                Text("macOS shows Wi-Fi names to apps only with Location access. NetMeter never uses your location; without access, networks are still told apart by their router and you can rename them.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("About Metering") {
                Text("Internet-capable connections only: a port with no router, like a direct cable to a NAS, is never counted. Local transfers over your normal Wi-Fi or Ethernet are counted, because macOS gives a sandboxed app no way to tell them apart. VPN traffic is counted once, on the network underneath. History is stored only on this Mac. NetMeter contacts nothing, except your router if you turn on router monitoring.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Learn More") { model.openHelp() }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Networks

private struct NetworksPane: View {
    @Bindable var model: SettingsModel

    var body: some View {
        HSplitView {
            List(model.networks, selection: $model.selection) { n in
                HStack {
                    Image(systemName: "circle.fill").font(.system(size: 7))
                        .foregroundStyle(model.connected.contains(n.id) ? .green : .clear)
                        .accessibilityLabel(model.connected.contains(n.id) ? "Connected" : "")
                    Text(n.name)
                    Spacer()
                    if n.paused { Text("Paused").font(.caption).foregroundStyle(.secondary) }
                }
                .tag(n.id)
            }
            .frame(minWidth: 190, maxWidth: 250)

            if let id = model.selection, let n = model.store.networks[id] {
                NetworkForm(model: model, network: n).id(id)
            } else {
                Text("Networks appear here once the Mac connects to them.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { model.reload() }
    }
}

private struct NetworkForm: View {
    let model: SettingsModel
    @State var network: UsageStore.Network
    @State private var capGB = ""
    @State private var capError = false
    @State private var mergeTarget: UsageStore.Network?
    @State private var confirmDelete = false

    var body: some View {
        let c = model.store.cycleUsage(network.id)
        let used = c.rx + c.tx
        // A router's household record and a Mac network measure different things: never mix them.
        let targets = model.networks.filter { $0.id != network.id && $0.isRouter == network.isRouter }
        Form {
            Section {
                TextField("Name", text: $network.name)
                    .onSubmit { network.autoName = false; model.save(network) }
                LabeledContent("Connection", value: network.isRouter ? String(localized: "Router (household)") : network.kind)
                Toggle("Pause metering", isOn: $network.paused)
                    .onChange(of: network.paused) { model.save(network) }
            }
            Section("Billing Cycle") {
                Picker("Starts on day", selection: $network.resetDay) {
                    ForEach(1...31, id: \.self) { Text("\($0)").tag($0) }
                }
                .onChange(of: network.resetDay) { model.save(network) }
                TextField("Data cap in GB (empty for none)", text: $capGB)
                    .onSubmit {
                        guard let cap = Units.parseCap(gigabytes: capGB) else { capError = true; return }
                        capError = false
                        network.capBytes = cap
                        model.save(network)
                    }
                if capError {
                    Text("Enter a number of gigabytes, like 200 or 1.5.").font(.caption).foregroundStyle(.red)
                }
                LabeledContent("Since \(c.start.date.formatted(date: .abbreviated, time: .omitted))") {
                    Text("↓ \(Units.bytes(c.rx).trimmed)  ↑ \(Units.bytes(c.tx).trimmed)").monospacedDigit()
                }
                if network.capBytes > 0 {
                    ProgressView(value: min(Double(used), Double(network.capBytes)), total: Double(network.capBytes)) {
                        Text("\(Units.bytes(used).trimmed) of \(Units.bytes(UInt64(network.capBytes)).trimmed)").monospacedDigit()
                    }
                    Text("You'll get a notification at 80% and 100% of the cap.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                HStack {
                    Menu("Merge Into") {
                        ForEach(targets) { other in Button(other.name) { mergeTarget = other } }
                    }
                    .disabled(targets.isEmpty)
                    .fixedSize()
                    Spacer()
                    Button("Delete Network…", role: .destructive) { confirmDelete = true }
                }
                Text("Merge a network into another after a router swap, or to count Wi-Fi and Ethernet to the same router together.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { capGB = network.capBytes > 0 ? String(format: "%g", Double(network.capBytes) / 1e9) : "" }
        .alert("Merge \(network.name) into \(mergeTarget?.name ?? "")?", isPresented: Binding(get: { mergeTarget != nil }, set: { if !$0 { mergeTarget = nil } })) {
            Button("Merge", role: .destructive) { if let t = mergeTarget { model.merge(network.id, into: t.id) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All of its history moves to \(mergeTarget?.name ?? ""), and this network is removed. This cannot be undone.")
        }
        .alert("Delete \(network.name)?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { model.delete(network.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its whole history is removed. If it was used today, today's splits are removed too. This cannot be undone.")
        }
    }
}
