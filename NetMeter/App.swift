import AppKit
import SwiftUI

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let monitor = Monitor(store: UsageStore())
    private lazy var router = RouterMonitor(monitor: monitor)
    private var statusItem: StatusItemController?
    private var settings: SettingsWindowController?
    private var welcome: NSWindow?
    private var help: NSWindow?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Existing installs already have networks: they skip the welcome.
        let firstRun = !UserDefaults.standard.bool(forKey: "welcomed") && monitor.store.networks.isEmpty
        UserDefaults.standard.set(true, forKey: "welcomed")
        installMainMenu()
        statusItem = StatusItemController(monitor: monitor, actions: .init(
            settings: { [weak self] in self?.showSettings(nil) },
            history: { [weak self] in self?.showSettings(.history) },
            help: { [weak self] in self?.showHelp() }))
        monitor.onTick = { [weak self] in
            self?.statusItem?.update()
            self?.settings?.model.tick() // only while Settings is open
        }
        monitor.start()
        _ = router // resumes polling if a router is enrolled
        if firstRun { showWelcome() }
    }

    /// Opening the app again shows Settings: macOS 26+ lets users hide menu bar items and the app
    /// cannot tell, so this is the way back in.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings(nil)
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { monitor.flush(final: true) }

    // MARK: Windows

    private func showSettings(_ pane: SettingsWindowController.Pane?) {
        if settings == nil {
            let model = SettingsModel(monitor: monitor, router: router) { [weak self] in self?.showHelp() }
            let controller = SettingsWindowController(model: model)
            controller.onClose = { [weak self] in DispatchQueue.main.async { self?.settings = nil } }
            settings = controller
        }
        if let pane { settings?.show(pane) }
        NSApp.activate()
        settings?.showWindow(nil)
    }

    @objc func openSettings(_ sender: Any?) { showSettings(nil) }

    @objc func showHelp(_ sender: Any? = nil) {
        help = help ?? window(String(localized: "NetMeter Help"), HelpView())
        NSApp.activate()
        help?.makeKeyAndOrderFront(nil)
    }

    private func showWelcome() {
        let view = WelcomeView(done: { [weak self] in self?.welcome?.close() },
                               openSettings: { [weak self] in self?.welcome?.close(); self?.showSettings(.general) })
        welcome = window(String(localized: "Welcome to NetMeter"), view)
        NSApp.activate()
        welcome?.makeKeyAndOrderFront(nil)
    }

    private func window(_ title: String, _ view: some View) -> NSWindow {
        let w = NSWindow(contentViewController: NSHostingController(rootView: view))
        w.title = title
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        return w
    }

    /// Drop SwiftUI windows on close so idle memory returns to the AppKit-only baseline.
    func windowWillClose(_ notification: Notification) {
        let w = notification.object as? NSWindow
        DispatchQueue.main.async {
            if w === self.help { self.help = nil }
            if w === self.welcome { self.welcome = nil }
        }
    }

    // MARK: Menus

    /// Not shown (the app has no Dock icon), but its key equivalents work while a window is
    /// active: ⌘, ⌘W ⌘Q ⌘? and text editing in Settings.
    private func installMainMenu() {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        func item(_ title: String, _ action: Selector?, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        _ = add("NetMeter", [
            item(String(localized: "About NetMeter"), #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item(String(localized: "Settings…"), #selector(openSettings(_:)), ","),
            .separator(),
            item(String(localized: "Hide NetMeter"), #selector(NSApplication.hide(_:)), "h"),
            item(String(localized: "Quit NetMeter"), #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = add(String(localized: "Edit"), [
            item(String(localized: "Undo"), Selector(("undo:")), "z"),
            item(String(localized: "Redo"), Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item(String(localized: "Cut"), #selector(NSText.cut(_:)), "x"),
            item(String(localized: "Copy"), #selector(NSText.copy(_:)), "c"),
            item(String(localized: "Paste"), #selector(NSText.paste(_:)), "v"),
            item(String(localized: "Select All"), #selector(NSText.selectAll(_:)), "a"),
        ])
        NSApp.windowsMenu = add(String(localized: "Window"), [item(String(localized: "Close"), #selector(NSWindow.performClose(_:)), "w")])
        NSApp.helpMenu = add(String(localized: "Help"), [item(String(localized: "NetMeter Help"), #selector(showHelp(_:)), "?")])
        NSApp.mainMenu = main
    }
}
