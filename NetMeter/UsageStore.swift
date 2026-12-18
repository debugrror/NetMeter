import CryptoKit
import Foundation
import SQLite3

/// Usage history in the system SQLite: one row per network per local day. Billing cycles are
/// derived when reading, so changing a reset day re-buckets history correctly.
final class UsageStore {
    static let routerKind = "Router"

    struct Network: Identifiable, Hashable {
        let id: String
        var name: String
        var kind: String
        var resetDay: Int
        var capBytes: Int64 // 0 = no cap
        var paused: Bool
        var autoName: Bool // still the generated name; replaced by the SSID when one becomes readable
        /// Household usage read from a router; never added to the Mac's own totals.
        var isRouter: Bool { kind == UsageStore.routerKind }
    }

    struct DayRow: Identifiable, Hashable {
        var id: String { day + networkID }
        let day: String, networkID: String, network: String, kind: String, rx: UInt64, tx: UInt64
    }

    /// A split: the Mac's usage today at the moment it was taken.
    struct Split { let startedAt: Date, rx: UInt64, tx: UInt64 }

    typealias Bytes = (rx: UInt64, tx: UInt64)
    private struct Key: Hashable { let id: String, day: String }

    private var db: OpaquePointer?
    private var pending: [Key: Bytes] = [:]
    private(set) var networks: [String: Network] = [:]
    private var salt = ""

    // Today's and this cycle's totals, kept current by add() so the menu bar never queries per tick.
    private var cacheDay = ""
    private var todayCache: [String: Bytes] = [:]
    private var cycleCache: [String: (start: String, rx: UInt64, tx: UInt64)] = [:]

    init(path: URL? = nil) {
        let url = path ?? {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("NetMeter", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("usage.sqlite")
        }()
        guard sqlite3_open(url.path, &db) == SQLITE_OK else {
            NSLog("NetMeter: cannot open database: %@", String(cString: sqlite3_errmsg(db)))
            return
        }
        for sql in [
            "PRAGMA synchronous=FULL", "PRAGMA fullfsync=ON",
            "CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT NOT NULL)",
            """
            CREATE TABLE IF NOT EXISTS network(id TEXT PRIMARY KEY, name TEXT NOT NULL, kind TEXT NOT NULL,
              reset_day INTEGER NOT NULL DEFAULT 1, cap_bytes INTEGER NOT NULL DEFAULT 0,
              paused INTEGER NOT NULL DEFAULT 0, auto_name INTEGER NOT NULL DEFAULT 1)
            """,
            "CREATE TABLE IF NOT EXISTS alias(key TEXT PRIMARY KEY, network_id TEXT NOT NULL)",
            """
            CREATE TABLE IF NOT EXISTS usage(network_id TEXT NOT NULL, day TEXT NOT NULL,
              rx INTEGER NOT NULL, tx INTEGER NOT NULL, PRIMARY KEY(network_id, day)) WITHOUT ROWID
            """,
            """
            CREATE TABLE IF NOT EXISTS split(id INTEGER PRIMARY KEY, day TEXT NOT NULL, started_at REAL NOT NULL,
              rx INTEGER NOT NULL, tx INTEGER NOT NULL)
            """,
        ] { run(sql) }
        run("SELECT v FROM meta WHERE k='salt'") { self.salt = text($0, 0) }
        if salt.isEmpty {
            salt = UUID().uuidString
            run("INSERT INTO meta VALUES('salt', ?)", [salt])
        }
        loadNetworks()
    }

    // MARK: Identity

    /// Salted hash of the connection type and the router's IP and MAC, so no router address is stored.
    func key(kind: LinkKind, signature: String?) -> String {
        SHA256.hash(data: Data("\(salt)|\(kind.rawValue)|\(signature ?? "unidentified")".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Maps a link to a network, creating one on first sight. `signature` nil means "router not
    /// identified": one shared "Unidentified" network per connection type.
    func networkID(kind: LinkKind, displayName: String, signature: String?, ssid: String?) -> String {
        let key = key(kind: kind, signature: signature)
        var id: String?
        run("SELECT network_id FROM alias WHERE key=?", [key]) { id = text($0, 0) }
        if let id, var n = networks[id] {
            if n.autoName, let ssid, n.name != ssid { n.name = ssid; update(n) }
            return id
        }
        let name = ssid ?? (signature == nil ? "Unidentified \(displayName)" : "\(displayName) · \(key.prefix(4))")
        let newID = createNetwork(name: name, kind: kind.rawValue, autoName: ssid == nil)
        run("INSERT OR REPLACE INTO alias VALUES(?,?)", [key, newID])
        return newID
    }

    /// A network with no router alias, e.g. the household record of an enrolled router.
    func createNetwork(name: String, kind: String, autoName: Bool = false) -> String {
        let id = UUID().uuidString
        run("INSERT INTO network(id, name, kind, auto_name) VALUES(?,?,?,?)", [id, name, kind, autoName ? 1 : 0])
        loadNetworks()
        return id
    }

    func update(_ n: Network) {
        run("UPDATE network SET name=?, reset_day=?, cap_bytes=?, paused=?, auto_name=? WHERE id=?",
            [n.name, n.resetDay, n.capBytes, n.paused ? 1 : 0, n.autoName ? 1 : 0, n.id])
        loadNetworks()
        cycleCache[n.id] = nil
    }

    /// Moves all history and router aliases of `from` into `into` (e.g. after a router swap).
    /// Splits hold aggregates, so they stay valid.
    @discardableResult
    func merge(_ from: String, into: String) -> Bool {
        guard flush() else { return false }
        let ok = transaction {
            run("""
                INSERT INTO usage SELECT ?, day, rx, tx FROM usage WHERE network_id=?
                ON CONFLICT(network_id, day) DO UPDATE SET rx=rx+excluded.rx, tx=tx+excluded.tx
                """, [into, from])
            && run("DELETE FROM usage WHERE network_id=?", [from])
            && run("UPDATE alias SET network_id=? WHERE network_id=?", [into, from])
            && run("DELETE FROM network WHERE id=?", [from])
        }
        loadNetworks()
        invalidate()
        return ok
    }

    /// Deleting a Mac network that has usage today also drops today's splits: their baselines
    /// included it, so they could no longer be subtracted correctly.
    @discardableResult
    func delete(_ id: String) -> Bool {
        guard flush() else { return false }
        let today = Day.today().string
        var usedToday = false
        run("SELECT 1 FROM usage WHERE network_id=? AND day=? AND rx+tx>0", [id, today]) { _ in usedToday = true }
        let dropSplits = usedToday && networks[id]?.isRouter == false
        let ok = transaction {
            run("DELETE FROM usage WHERE network_id=?", [id])
            && run("DELETE FROM alias WHERE network_id=?", [id])
            && run("DELETE FROM network WHERE id=?", [id])
            && (!dropSplits || run("DELETE FROM split WHERE day=?", [today]))
        }
        loadNetworks()
        invalidate()
        return ok
    }

    // MARK: Usage

    /// Counts bytes in memory; `flush()` writes them. Paused networks drop bytes, by design.
    func add(network id: String, day: Day, rx: UInt64, tx: UInt64) {
        guard rx | tx != 0, networks[id]?.paused == false else { return }
        let k = Key(id: id, day: day.string)
        pending[k] = sum(pending[k], (rx, tx))
        guard k.day == cacheDay else { invalidate(); return } // late bytes for another day: reload lazily
        todayCache[id] = sum(todayCache[id], (rx, tx))
        if let c = cycleCache[id] { cycleCache[id] = (c.start, c.rx + rx, c.tx + tx) }
    }

    /// Writes pending bytes in one transaction; on failure they stay pending for the next try.
    @discardableResult
    func flush() -> Bool {
        guard !pending.isEmpty else { return true }
        let ok = transaction {
            pending.allSatisfy { k, v in
                run("""
                    INSERT INTO usage VALUES(?,?,?,?)
                    ON CONFLICT(network_id, day) DO UPDATE SET rx=rx+excluded.rx, tx=tx+excluded.tx
                    """, [k.id, k.day, v.rx, v.tx])
            }
        }
        if ok { pending = [:] }
        return ok
    }

    /// Every network's usage on `day`, unflushed bytes included. Cached for the current day.
    func usage(on day: Day = .today()) -> [String: Bytes] {
        ensureCache(day)
        return todayCache
    }

    /// Total from `from` to `to` inclusive, unflushed bytes included.
    func usage(_ id: String, from: Day, to: Day) -> Bytes {
        var total: Bytes = (0, 0)
        run("SELECT COALESCE(SUM(rx),0), COALESCE(SUM(tx),0) FROM usage WHERE network_id=? AND day BETWEEN ? AND ?",
            [id, from.string, to.string]) {
            total = (UInt64(sqlite3_column_int64($0, 0)), UInt64(sqlite3_column_int64($0, 1)))
        }
        for (k, v) in pending where k.id == id && k.day >= from.string && k.day <= to.string { total = sum(total, v) }
        return total
    }

    func cycleUsage(_ id: String, today: Day = .today()) -> (start: Day, rx: UInt64, tx: UInt64) {
        ensureCache(today)
        let start = Cycle.start(of: today, resetDay: networks[id]?.resetDay ?? 1)
        if let c = cycleCache[id], c.start == start.string { return (start, c.rx, c.tx) }
        let u = usage(id, from: start, to: today)
        cycleCache[id] = (start.string, u.rx, u.tx)
        return (start, u.rx, u.tx)
    }

    /// Every stored day, newest first; `network` nil = all networks.
    func days(network: String? = nil) -> [DayRow] {
        flush()
        var rows: [DayRow] = []
        run("SELECT day, network_id, rx, tx FROM usage WHERE ?1 IS NULL OR network_id=?1 ORDER BY day DESC", [network]) {
            let n = self.networks[text($0, 1)]
            rows.append(DayRow(day: text($0, 0), networkID: text($0, 1), network: n?.name ?? "Deleted", kind: n?.kind ?? "",
                               rx: UInt64(sqlite3_column_int64($0, 2)), tx: UInt64(sqlite3_column_int64($0, 3))))
        }
        return rows
    }

    /// Forgets every network's usage on `day` (and its splits). Networks and settings stay.
    @discardableResult
    func reset(day: Day) -> Bool {
        let ok = transaction { run("DELETE FROM usage WHERE day=?", [day.string]) && run("DELETE FROM split WHERE day=?", [day.string]) }
        if ok { pending = pending.filter { $0.key.day != day.string } }
        invalidate()
        return ok
    }

    /// Forgets all usage and splits. Networks, aliases, names and billing settings stay.
    @discardableResult
    func clearHistory() -> Bool {
        let ok = transaction { run("DELETE FROM usage") && run("DELETE FROM split") }
        if ok { pending = [:] }
        invalidate()
        return ok
    }

    // MARK: Splits

    /// Today's splits, oldest first. Older days' splits are removed on the way.
    func splits(on day: Day) -> [Split] {
        run("DELETE FROM split WHERE day<>?", [day.string])
        var out: [Split] = []
        run("SELECT started_at, rx, tx FROM split WHERE day=? ORDER BY id", [day.string]) {
            out.append(Split(startedAt: Date(timeIntervalSince1970: sqlite3_column_double($0, 0)),
                             rx: UInt64(sqlite3_column_int64($0, 1)), tx: UInt64(sqlite3_column_int64($0, 2))))
        }
        return out
    }

    func addSplit(day: Day, at date: Date = Date(), rx: UInt64, tx: UInt64) {
        run("INSERT INTO split(day, started_at, rx, tx) VALUES(?,?,?,?)", [day.string, date.timeIntervalSince1970, rx, tx])
    }

    func undoSplit(day: Day) {
        run("DELETE FROM split WHERE id=(SELECT MAX(id) FROM split WHERE day=?)", [day.string])
    }

    // MARK: SQLite

    private func ensureCache(_ day: Day) {
        let s = day.string
        guard cacheDay != s else { return }
        cacheDay = s
        cycleCache = [:]
        todayCache = [:]
        run("SELECT network_id, rx, tx FROM usage WHERE day=?", [s]) {
            self.todayCache[text($0, 0)] = (UInt64(sqlite3_column_int64($0, 1)), UInt64(sqlite3_column_int64($0, 2)))
        }
        for (k, v) in pending where k.day == s { todayCache[k.id] = sum(todayCache[k.id], v) }
    }

    private func invalidate() { cacheDay = "" }

    private func loadNetworks() {
        networks = [:]
        run("SELECT id, name, kind, reset_day, cap_bytes, paused, auto_name FROM network") {
            let n = Network(id: text($0, 0), name: text($0, 1), kind: text($0, 2), resetDay: Int(sqlite3_column_int64($0, 3)),
                            capBytes: sqlite3_column_int64($0, 4), paused: sqlite3_column_int64($0, 5) != 0,
                            autoName: sqlite3_column_int64($0, 6) != 0)
            self.networks[n.id] = n
        }
    }

    /// Runs `body` (a chain of `run(...) && run(...)`) atomically; any failed statement rolls back all.
    private func transaction(_ body: () -> Bool) -> Bool {
        guard run("BEGIN IMMEDIATE") else { return false }
        if body(), run("COMMIT") { return true }
        run("ROLLBACK")
        return false
    }

    @discardableResult
    private func run(_ sql: String, _ args: [Any?] = [], row: ((OpaquePointer) -> Void)? = nil) -> Bool {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else {
            NSLog("NetMeter SQL error: %@", String(cString: sqlite3_errmsg(db)))
            return false
        }
        defer { sqlite3_finalize(st) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, arg) in args.enumerated() {
            let i = Int32(i + 1)
            switch arg {
            case let s as String: sqlite3_bind_text(st, i, s, -1, transient)
            case let n as Int: sqlite3_bind_int64(st, i, Int64(n))
            case let n as Int64: sqlite3_bind_int64(st, i, n)
            case let n as UInt64: sqlite3_bind_int64(st, i, Int64(clamping: n))
            case let n as Double: sqlite3_bind_double(st, i, n)
            default: sqlite3_bind_null(st, i)
            }
        }
        while true {
            switch sqlite3_step(st) {
            case SQLITE_ROW: row?(st)
            case SQLITE_DONE: return true
            default:
                NSLog("NetMeter SQL error: %@", String(cString: sqlite3_errmsg(db)))
                return false
            }
        }
    }
}

private func text(_ st: OpaquePointer, _ col: Int32) -> String {
    sqlite3_column_text(st, col).map { String(cString: $0) } ?? ""
}

private func sum(_ a: UsageStore.Bytes?, _ b: UsageStore.Bytes) -> UsageStore.Bytes {
    ((a?.rx ?? 0) + b.rx, (a?.tx ?? 0) + b.tx)
}
