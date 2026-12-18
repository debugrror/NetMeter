import AppKit

/// Display preferences shared by the menu bar item, its menu and Settings.
enum Prefs {
    static let changed = Notification.Name("NetMeter.displayChanged")
    private static var d: UserDefaults { .standard }

    static var mode: DisplayMode {
        get { DisplayMode(rawValue: d.string(forKey: "mode") ?? "") ?? .stacked }
        set {
            d.set(newValue.rawValue, forKey: "mode")
            d.set(newValue.rawValue, forKey: newValue.isSpeed ? "lastSpeedMode" : "lastUsageMode")
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    static var bits: Bool {
        get { d.bool(forKey: "bits") }
        set { d.set(newValue, forKey: "bits"); NotificationCenter.default.post(name: changed, object: nil) }
    }

    /// Option-click switches between the last speed mode and the last usage mode used.
    static func toggleSpeedUsage() {
        mode = mode // records the mode being left, which may predate the last-mode keys
        mode = mode.isSpeed ? DisplayMode(rawValue: d.string(forKey: "lastUsageMode") ?? "") ?? .today
                            : DisplayMode(rawValue: d.string(forKey: "lastSpeedMode") ?? "") ?? .stacked
    }
}

/// The menu bar item: fixed width, monospaced text, redrawn only when the text changes.
final class StatusItemController: NSObject, NSMenuDelegate {
    struct Actions { let settings: () -> Void, history: () -> Void, help: () -> Void }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let monitor: Monitor
    private let actions: Actions
    private var lastText = ""
    private var mode = Prefs.mode, bits = Prefs.bits

    init(monitor: Monitor, actions: Actions) {
        self.monitor = monitor
        self.actions = actions
        super.init()
        item.autosaveName = "NetMeter"
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        applyMode()
        NotificationCenter.default.addObserver(forName: Prefs.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyMode() }
        }
        // Option- and Shift-clicks change the display instead of opening the menu. A local monitor
        // sees the click before the status item does; every other click passes through untouched,
        // so the menu keeps native tracking, keyboard navigation and VoiceOver.
        // ponytail: never removed, the item lives as long as the app.
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, let button = self.item.button, event.window == button.window else { return event }
            switch event.modifierFlags.intersection([.option, .shift, .command, .control]) {
            case .option: Prefs.toggleSpeedUsage(); return nil
            case .shift: Prefs.bits.toggle(); return nil
            default: return event
            }
        }
        #if DEBUG
        // Test hook: `click`, `option`, `shift` post a real mouse-down on the button (so the monitor
        // above sees it); `close` dismisses the menu; anything else presses the top-level item with that title.
        DistributedNotificationCenter.default().addObserver(forName: .init("NetMeterTest"), object: nil, queue: .main) { [weak self] n in
            let cmd = n.object as? String ?? ""
            MainActor.assumeIsolated {
                guard let self, let button = self.item.button, let window = button.window else { return }
                let flags: NSEvent.ModifierFlags = cmd == "option" ? .option : cmd == "shift" ? .shift : []
                switch cmd {
                case "click", "option", "shift":
                    let p = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        NSApp.postEvent(NSEvent.mouseEvent(with: type, location: p, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
                    }
                case "close": self.item.menu?.cancelTracking()
                case "cancel": NSApp.abortModal() // dismisses an open alert as Cancel
                default:
                    guard let menu = self.item.menu, let i = menu.items.firstIndex(where: { $0.title == cmd }) else { return }
                    menu.cancelTracking(); menu.performActionForItem(at: i)
                }
            }
        }
        #endif
    }

    func update() {
        let text = mode.text(reading(), bits: bits)
        guard text != lastText else { return }
        lastText = text
        item.button?.attributedTitle = Self.attributed(text, mode: mode)
    }

    /// Fills only what the mode shows: speed modes never touch the store.
    private func reading() -> DisplayMode.Reading {
        var r = DisplayMode.Reading()
        switch mode {
        case .stacked, .line, .combined: r.down = monitor.downRate; r.up = monitor.upRate
        case .today, .todayDown, .todayUp: (r.todayRx, r.todayTx) = monitor.macToday()
        case .total: r.cycle = monitor.activeNetworks.filter { !$0.isRouter }.reduce(0) { let c = monitor.store.cycleUsage($1.id); return $0 + c.rx + c.tx }
        }
        return r
    }

    static func attributed(_ text: String, mode: DisplayMode) -> NSAttributedString {
        let stacked = mode == .stacked
        let p = NSMutableParagraphStyle()
        p.alignment = .right
        if stacked { p.maximumLineHeight = 10; p.minimumLineHeight = 10 }
        // No foreground colour: the button tints it for light, dark and tinted menu bars.
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: stacked ? 9 : 12, weight: .medium),
            .paragraphStyle: p,
            .baselineOffset: stacked ? -5 : 0,
        ])
    }

    /// Width comes from the formatted text, which has a fixed character count in a monospaced
    /// font, so the item never shifts the icons next to it.
    private func applyMode() {
        mode = Prefs.mode; bits = Prefs.bits
        let sample = Self.attributed(mode.text(.init(), bits: bits), mode: mode)
        item.length = ceil(sample.size().width) + 8
        lastText = ""
        update()
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let store = monitor.store, today = Day.today()
        let active = monitor.activeNetworks
        let activeIDs = Set(active.map(\.id))

        // Today: the Mac's total, then each network used today (connected first, then busiest).
        menu.addItem(.sectionHeader(title: String(localized: "Today")))
        let mac = monitor.macToday(today)
        menu.addItem(info(String(localized: "\(fmt(mac.rx + mac.tx)) total on this Mac")))
        var used: [(network: UsageStore.Network, rx: UInt64, tx: UInt64)] = []
        for (id, u) in store.usage(on: today) where u.rx + u.tx > 0 {
            if let n = store.networks[id] { used.append((n, u.rx, u.tx)) }
        }
        func rank(_ e: (network: UsageStore.Network, rx: UInt64, tx: UInt64)) -> (Int, UInt64) {
            (activeIDs.contains(e.network.id) ? 0 : 1, UInt64.max - (e.rx + e.tx))
        }
        used.sort { rank($0) < rank($1) }
        for e in used.prefix(8) { menu.addItem(row(e.network.name, e.rx, e.tx)) }
        if used.count > 8 { menu.addItem(info(String(localized: "+\(used.count - 8) more in History"))) }

        if let split = monitor.currentSplit() {
            menu.addItem(.sectionHeader(title: String(localized: "Since \(split.since.formatted(date: .omitted, time: .shortened))")))
            menu.addItem(row(String(localized: "This Mac"), split.rx, split.tx))
            menu.addItem(action(String(localized: "Undo Split")) { [weak self] in self?.monitor.undoSplit() })
        }

        // The networks the Mac is on now, with their billing cycle.
        menu.addItem(.separator())
        if active.isEmpty { menu.addItem(info(String(localized: "Not connected"))) }
        for n in active {
            let c = store.cycleUsage(n.id, today: today)
            menu.addItem(.sectionHeader(title: n.paused ? String(localized: "\(n.name) (paused)") : n.name))
            menu.addItem(info(n.capBytes > 0 ? String(localized: "\(fmt(c.rx + c.tx)) of \(fmt(UInt64(n.capBytes))) this cycle")
                                             : String(localized: "\(fmt(c.rx + c.tx)) this cycle")))
            menu.addItem(info(String(localized: "Cycle began \(c.start.date.formatted(.dateTime.day().month(.abbreviated)))")))
            menu.addItem(action(n.paused ? String(localized: "Resume Metering") : String(localized: "Pause Metering")) { [weak self] in
                var n = n
                n.paused.toggle()
                self?.monitor.store.update(n)
                self?.monitor.onTick?()
            })
        }

        menu.addItem(.separator())
        menu.addItem(action(String(localized: "Start Split")) { [weak self] in self?.monitor.startSplit() })
        let reset = action(String(localized: "Reset Today…")) { [weak self] in
            DispatchQueue.main.async { self?.confirmReset() } // after the menu has closed
        }
        reset.isEnabled = !used.isEmpty
        menu.addItem(reset)

        menu.addItem(.separator())
        let display = NSMenuItem(title: String(localized: "Display"), action: nil, keyEquivalent: "")
        display.submenu = displayMenu()
        menu.addItem(display)
        menu.addItem(action(String(localized: "Show History")) { [weak self] in self?.actions.history() })
        menu.addItem(action(String(localized: "Settings…"), key: ",") { [weak self] in self?.actions.settings() })
        menu.addItem(action(String(localized: "NetMeter Help"), key: "?") { [weak self] in self?.actions.help() })
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: String(localized: "Quit NetMeter"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func displayMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        let groups: [(String, [DisplayMode])] = [
            (String(localized: "Speed"), [.stacked, .line, .combined]),
            (String(localized: "Today"), [.today, .todayDown, .todayUp]),
            (String(localized: "Billing Cycle"), [.total]),
        ]
        for (title, modes) in groups {
            m.addItem(.sectionHeader(title: title))
            for mode in modes { m.addItem(action(mode.title, on: self.mode == mode) { Prefs.mode = mode }) }
        }
        m.addItem(.separator())
        m.addItem(action(String(localized: "Show Speeds in Bits per Second"), on: bits) { Prefs.bits.toggle() })
        m.addItem(info(String(localized: "Option-click the meter: speed or usage. Shift-click: bits or bytes.")))
        return m
    }

    private func confirmReset() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = String(localized: "Reset today's usage?")
        alert.informativeText = String(localized: "This permanently removes today's recorded downloads, uploads and splits for all networks. Current billing totals will also decrease. Earlier days are kept.")
        let reset = alert.addButton(withTitle: String(localized: "Reset Today"))
        reset.hasDestructiveAction = true
        reset.keyEquivalent = "" // Return must not erase data
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        if alert.runModal() == .alertFirstButtonReturn { monitor.resetToday() }
    }

    private func fmt(_ n: UInt64) -> String { Units.bytes(n).trimmed }

    private func info(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    /// "Name        ↓ 1.20 GB   ↑ 310 MB" with the numbers right-aligned in columns.
    private func row(_ name: String, _ rx: UInt64, _ tx: UInt64) -> NSMenuItem {
        let shortName = name.count > 24 ? name.prefix(23) + "…" : name
        let p = NSMutableParagraphStyle()
        p.tabStops = [NSTextTab(textAlignment: .right, location: 250), NSTextTab(textAlignment: .right, location: 330)]
        let i = info("")
        i.attributedTitle = NSAttributedString(string: "\(shortName)\t↓ \(fmt(rx))\t↑ \(fmt(tx))", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
            .paragraphStyle: p,
            .foregroundColor: NSColor.labelColor,
        ])
        return i
    }

    private func action(_ title: String, on: Bool = false, key: String = "", _ run: @escaping () -> Void) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(fire), keyEquivalent: key)
        i.target = self
        i.representedObject = run
        i.state = on ? .on : .off
        return i
    }

    @objc private func fire(_ sender: NSMenuItem) { (sender.representedObject as? () -> Void)?() }
}
