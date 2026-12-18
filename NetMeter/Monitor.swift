import AppKit
import Network
import UserNotifications

/// Samples counters once a second, credits bytes to the network each port is on, and keeps the
/// live rate. Everything runs on the main queue: a tick costs microseconds.
final class Monitor {
    private struct Tracked {
        var link: Link
        let index: UInt32
        var last: IfSample
        var lastTime = ContinuousClock.now
        var networkID: String?
        /// Bytes seen before the router was identified, by local day.
        var unresolved: [String: UsageStore.Bytes] = [:]
        var unresolvedTicks = 0
    }

    let store: UsageStore
    var onTick: (() -> Void)?
    private(set) var downRate = 0.0, upRate = 0.0

    private var tracked: [String: Tracked] = [:]
    private var timer: DispatchSourceTimer?
    private let path = NWPathMonitor()
    private var lastRateTime = ContinuousClock.now
    private var rateRx: UInt64 = 0, rateTx: UInt64 = 0
    private var ticks = 0

    init(store: UsageStore) { self.store = store }

    /// Networks the Mac is on right now (deduplicated when two ports share one).
    var activeNetworks: [UsageStore.Network] {
        var seen = Set<String>()
        return links.compactMap { l in
            tracked[l.bsd]?.networkID.flatMap { seen.insert($0).inserted ? store.networks[$0] : nil }
        }
    }

    /// Current ports, the one macOS routes through first.
    var links: [Link] {
        let order = path.currentPath.availableInterfaces.map(\.name)
        func rank(_ l: Link) -> (Int, String) { (order.firstIndex(of: l.bsd) ?? 99, l.bsd) }
        return tracked.values.map(\.link).sorted { rank($0) < rank($1) }
    }

    func interface(named bsd: String) -> NWInterface? {
        path.currentPath.availableInterfaces.first { $0.name == bsd }
    }

    func start() {
        refreshLinks()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(250))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t

        path.pathUpdateHandler = { [weak self] _ in MainActor.assumeIsolated { self?.networkChanged() } }
        path.start(queue: .main)

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.account(); self?.store.flush() }
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.networkChanged() }
        }
    }

    /// Credit the old network first, then look up which networks the ports are on now.
    func networkChanged() {
        account()
        refreshLinks()
    }

    /// Re-resolve every port's network: after a merge or delete, or once Location access allows SSID names.
    func reloadNetworks() {
        account()
        for bsd in tracked.keys { tracked[bsd]?.networkID = nil }
        refreshLinks()
        onTick?()
    }

    /// `final`: on quit, unidentified bytes go to the "Unidentified" network rather than being lost.
    func flush(final: Bool = false) {
        account()
        if final { for bsd in tracked.keys { settle(&tracked[bsd]!) } }
        store.flush()
        checkCaps()
    }

    // MARK: Today, splits, resets

    /// The Mac's usage today (router records excluded), unflushed and unidentified bytes included.
    func macToday(_ day: Day = .today()) -> UsageStore.Bytes {
        var rx: UInt64 = 0, tx: UInt64 = 0
        for (id, u) in store.usage(on: day) where store.networks[id]?.isRouter == false { rx += u.rx; tx += u.tx }
        for t in tracked.values { if let u = t.unresolved[day.string] { rx += u.rx; tx += u.tx } }
        return (rx, tx)
    }

    /// Usage since the latest split today; nil when there is none.
    func currentSplit() -> (since: Date, rx: UInt64, tx: UInt64)? {
        let day = Day.today()
        guard let s = store.splits(on: day).last else { return nil }
        let t = macToday(day)
        return (s.startedAt, t.rx >= s.rx ? t.rx - s.rx : 0, t.tx >= s.tx ? t.tx - s.tx : 0)
    }

    func startSplit() {
        account()
        let day = Day.today(), t = macToday(day)
        store.addSplit(day: day, rx: t.rx, tx: t.tx)
    }

    func undoSplit() { store.undoSplit(day: .today()) }

    /// Forgets today's usage on every network. The counters' baselines stay current, so nothing
    /// already counted can come back on the next tick.
    func resetToday() {
        account()
        let day = Day.today()
        for bsd in tracked.keys { tracked[bsd]?.unresolved[day.string] = nil }
        store.reset(day: day)
        onTick?()
    }

    func clearHistory() {
        account()
        for bsd in tracked.keys { tracked[bsd]?.unresolved = [:] }
        store.clearHistory()
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("alerted.") {
            UserDefaults.standard.removeObject(forKey: key)
        }
        onTick?()
    }

    // MARK: Sampling

    private func tick() {
        account()
        let now = ContinuousClock.now
        let dt = (now - lastRateTime) / .seconds(1)
        lastRateTime = now
        // ContinuousClock counts sleep; after a long gap show no rate rather than a spike.
        // The bytes were still counted by account().
        if dt < 3 { downRate = Double(rateRx) / dt; upRate = Double(rateTx) / dt } else { downRate = 0; upRate = 0 }
        rateRx = 0; rateTx = 0

        ticks += 1
        if ticks % 60 == 0 { flush(); refreshLinks() } // refresh also catches a missed path event
        else if tracked.values.contains(where: { $0.networkID == nil }) { refreshLinks() }
        onTick?()
    }

    private func account() {
        let day = Day.today()
        for (bsd, var t) in tracked {
            guard let s = Kernel.sample(index: t.index, name: bsd) else { settle(&t); tracked[bsd] = nil; continue }
            let rx = Counter.delta(prev: t.last.rxBytes, cur: s.rxBytes, prevPackets: t.last.rxPackets, curPackets: s.rxPackets)
            let tx = Counter.delta(prev: t.last.txBytes, cur: s.txBytes, prevPackets: t.last.txPackets, curPackets: s.txPackets)
            let now = ContinuousClock.now, seconds = (now - t.lastTime) / .seconds(1)
            t.last = s; t.lastTime = now
            guard Counter.plausible(rx, seconds: seconds), Counter.plausible(tx, seconds: seconds) else {
                NSLog("NetMeter: discarded implausible delta on %@ (rx %llu, tx %llu in %.1f s)", bsd, rx, tx, seconds)
                tracked[bsd] = t // the new reading is the baseline
                continue
            }
            rateRx += rx; rateTx += tx
            if let id = t.networkID {
                store.add(network: id, day: day, rx: rx, tx: tx)
            } else if rx | tx != 0 {
                let u = t.unresolved[day.string] ?? (0, 0)
                t.unresolved[day.string] = (u.rx + rx, u.tx + tx)
            }
            tracked[bsd] = t
        }
    }

    /// Books unidentified bytes to `id`, or to the "Unidentified" network when the port goes away first.
    private func settle(_ t: inout Tracked, into id: String? = nil) {
        guard !t.unresolved.isEmpty else { return }
        let id = id ?? store.networkID(kind: t.link.kind, displayName: t.link.displayName, signature: nil, ssid: nil)
        for (day, u) in t.unresolved { if let d = Day(day) { store.add(network: id, day: d, rx: u.rx, tx: u.tx) } }
        t.unresolved = [:]
    }

    private func refreshLinks() {
        var next: [String: Tracked] = [:]
        for link in NetworkIdentity.currentLinks() {
            let index = if_nametoindex(link.bsd)
            guard index != 0 else { continue }
            var t: Tracked
            if let old = tracked[link.bsd], old.index == index {
                t = old
            } else if let s = Kernel.sample(index: index, name: link.bsd) {
                t = Tracked(link: link, index: index, last: s) // first read is a baseline, never usage
            } else { continue }
            if link != t.link { t.networkID = nil; t.unresolvedTicks = 0 }
            t.link = link
            // The router's MAC usually appears within a second of joining; after 30 s give up
            // and use the shared "Unidentified" network for this connection type.
            if link.signature == nil { t.unresolvedTicks += 1 }
            if t.networkID == nil, link.signature != nil || t.unresolvedTicks > 30 {
                let id = store.networkID(kind: link.kind, displayName: link.displayName,
                                         signature: link.signature, ssid: NetworkIdentity.ssid(for: link))
                t.networkID = id
                settle(&t, into: id)
            }
            next[link.bsd] = t
        }
        for (bsd, var old) in tracked where next[bsd] == nil { settle(&old) }
        tracked = next
    }

    /// Notifies once per cycle at 80% and at 100% of a network's cap.
    private func checkCaps() {
        let defaults = UserDefaults.standard
        for n in store.networks.values where n.capBytes > 0 {
            let u = store.cycleUsage(n.id)
            let used = u.rx + u.tx, cap = UInt64(n.capBytes)
            let pct = used >= cap ? 100 : used >= cap - cap / 5 ? 80 : 0 // no multiply: cannot overflow
            let mark = u.start.string + (pct == 100 ? ":100" : ":080"), key = "alerted.\(n.id)"
            guard pct > 0, (defaults.string(forKey: key) ?? "") < mark else { continue }
            defaults.set(mark, forKey: key)
            let content = UNMutableNotificationContent()
            content.title = pct == 100 ? String(localized: "\(n.name): data cap reached") : String(localized: "\(n.name): 80% of data cap used")
            content.body = String(localized: "\(Units.bytes(used).trimmed) of \(Units.bytes(cap).trimmed) this billing cycle.")
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key + mark, content: content, trigger: nil))
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespaces) }
}
