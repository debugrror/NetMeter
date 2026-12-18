import Foundation

// Pure logic, no AppKit: compiled into the app and into Tests/run.sh.

enum Counter {
    /// Bytes moved between two reads of one kernel byte counter.
    /// The IFMIB source is 64-bit, so a lower value means the interface restarted from zero (count `cur`).
    /// ponytail: if Apple ever truncates IFMIB to 32 bits like NET_RT_IFLIST2, a drop while the packet
    /// counter kept rising is a wrap, not a reset.
    static func delta(prev: UInt64, cur: UInt64, prevPackets: UInt64, curPackets: UInt64) -> UInt64 {
        if cur >= prev { return cur - prev }
        if curPackets >= prevPackets, prev < 1 << 32 { return UInt64(UInt32(truncatingIfNeeded: cur &- prev)) }
        return cur
    }

    /// Guard against booking a since-boot counter as usage (e.g. a glitchy low read followed by the
    /// real value). 5 GB/s = 40 Gbit/s, above any port a Mac has today.
    static func plausible(_ delta: UInt64, seconds: Double) -> Bool {
        Double(delta) <= 5e9 * max(seconds, 1)
    }
}

enum Units {
    /// Always 9 characters ("12.3 MB/s", " 999 Kbps") so the menu bar item never changes width.
    static func rate(_ bytesPerSecond: Double, bits: Bool) -> String {
        bits ? scaled(bytesPerSecond * 8 / 1000, ["Kbps", "Mbps", "Gbps"])
             : scaled(bytesPerSecond / 1000, ["KB/s", "MB/s", "GB/s"])
    }

    /// Always 7 characters ("12.3 GB"). Decimal units (1 KB = 1000 B), as Finder uses.
    static func bytes(_ n: UInt64) -> String {
        scaled(Double(n) / 1000, ["KB", "MB", "GB", "TB"])
    }

    /// Bytes for a cap typed in decimal GB; 0 for empty (no cap), nil for anything not a sane number.
    static func parseCap(gigabytes text: String) -> Int64? {
        let s = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        if s.isEmpty { return 0 }
        guard let gb = Double(s), gb.isFinite, gb >= 0, gb <= 1_000_000 else { return nil }
        return Int64((gb * 1e9).rounded())
    }

    private static func scaled(_ value: Double, _ units: [String]) -> String {
        var v = max(value, 0), i = 0
        while v >= 999.5, i < units.count - 1 { v /= 1000; i += 1 }
        let s = v < 9.995 ? String(format: "%.2f", v) : v < 99.95 ? String(format: "%.1f", v) : String(format: "%.0f", v)
        return String(repeating: " ", count: max(0, 4 - s.count)) + s + " " + units[i]
    }
}

/// A local calendar day; its string form ("2026-12-18") sorts correctly and is the storage key.
struct Day: Hashable, Comparable {
    let y: Int, m: Int, d: Int

    static func today(_ date: Date = Date()) -> Day {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return Day(y: c.year!, m: c.month!, d: c.day!)
    }

    init(y: Int, m: Int, d: Int) { self.y = y; self.m = m; self.d = d }

    init?(_ s: String) {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        self.init(y: p[0], m: p[1], d: p[2])
    }

    var string: String { String(format: "%04d-%02d-%02d", y, m, d) }

    /// Local noon of this day, for display formatting only.
    var date: Date { Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: 12)) ?? Date() }

    func adding(days n: Int) -> Day {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day], from: cal.date(from: DateComponents(year: y, month: m, day: d + n))!)
        return Day(y: c.year!, m: c.month!, d: c.day!)
    }

    static func < (a: Day, b: Day) -> Bool { (a.y, a.m, a.d) < (b.y, b.m, b.d) }
}

enum Cycle {
    /// First day of the billing cycle containing `day`. A reset day past the end of a short month
    /// is clamped to that month's last day (31 -> 28 Feb).
    static func start(of day: Day, resetDay: Int) -> Day {
        let here = min(resetDay, daysIn(day.y, day.m))
        if day.d >= here { return Day(y: day.y, m: day.m, d: here) }
        let (py, pm) = day.m == 1 ? (day.y - 1, 12) : (day.y, day.m - 1)
        return Day(y: py, m: pm, d: min(resetDay, daysIn(py, pm)))
    }

    /// First day of the cycle after the one starting on `start`.
    static func next(_ start: Day, resetDay: Int) -> Day {
        let (y, m) = start.m == 12 ? (start.y + 1, 1) : (start.y, start.m + 1)
        return Day(y: y, m: m, d: min(resetDay, daysIn(y, m)))
    }

    static func previous(_ start: Day, resetDay: Int) -> Day {
        let (y, m) = start.m == 1 ? (start.y - 1, 12) : (start.y, start.m - 1)
        return Day(y: y, m: m, d: min(resetDay, daysIn(y, m)))
    }

    static func daysIn(_ y: Int, _ m: Int) -> Int {
        let cal = Calendar(identifier: .gregorian)
        let date = cal.date(from: DateComponents(year: y, month: m, day: 1))!
        return cal.range(of: .day, in: .month, for: date)!.count
    }
}

/// What the menu bar item shows. Raw values live in UserDefaults; "total" is v1's cycle mode.
enum DisplayMode: String, CaseIterable {
    case stacked, line, combined, today, todayDown, todayUp, total

    var isSpeed: Bool { self == .stacked || self == .line || self == .combined }

    var title: String {
        switch self {
        case .stacked: String(localized: "Download and Upload Speed, Stacked")
        case .line: String(localized: "Download and Upload Speed, One Line")
        case .combined: String(localized: "Combined Speed")
        case .today: String(localized: "Total Today")
        case .todayDown: String(localized: "Downloaded Today")
        case .todayUp: String(localized: "Uploaded Today")
        case .total: String(localized: "Current Cycle Usage")
        }
    }

    /// Only the fields the mode shows need filling in.
    struct Reading { var down = 0.0, up = 0.0, todayRx: UInt64 = 0, todayTx: UInt64 = 0, cycle: UInt64 = 0 }

    /// Fixed character count per mode (see Units), so the item's width never changes.
    func text(_ r: Reading, bits: Bool) -> String {
        switch self {
        case .stacked: "↑ \(Units.rate(r.up, bits: bits))\n↓ \(Units.rate(r.down, bits: bits))"
        case .line: "↓ \(Units.rate(r.down, bits: bits))  ↑ \(Units.rate(r.up, bits: bits))"
        case .combined: "⇅ \(Units.rate(r.down + r.up, bits: bits))"
        case .today: "⇅ \(Units.bytes(r.todayRx + r.todayTx))"
        case .todayDown: "↓ \(Units.bytes(r.todayRx))"
        case .todayUp: "↑ \(Units.bytes(r.todayTx))"
        case .total: "Σ \(Units.bytes(r.cycle))"
        }
    }
}

enum RouterCounter {
    /// Octets between two SNMP polls, or nil when it cannot be known (re-baseline instead).
    /// 64-bit (HC) counters: a decrease means the counter restarted. 32-bit counters: a decrease is
    /// one wrap, but only when the gap is well under the time the link needs to wrap at full speed
    /// (34 s at 1 Gbit/s); any longer gap may hide several wraps.
    static func delta(prev: UInt64, cur: UInt64, wide: Bool, seconds: Double, bitsPerSecond: Double) -> UInt64? {
        if wide { return cur >= prev ? cur - prev : nil }
        let wrapSeconds = 4_294_967_296 * 8 / max(bitsPerSecond, 1e6)
        guard seconds < wrapSeconds * 0.8, prev < 1 << 32, cur < 1 << 32 else { return nil }
        return cur >= prev ? cur - prev : cur + (1 << 32) - prev
    }

    /// Private, link-local or unique-local address: the only places router polling may send to.
    static func isLocal(_ address: String) -> Bool {
        let a = address.lowercased()
        if a.contains(":") { return a.hasPrefix("fe8") || a.hasPrefix("fe9") || a.hasPrefix("fea") || a.hasPrefix("feb") || a.hasPrefix("fc") || a.hasPrefix("fd") }
        let p = a.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168) || (p[0] == 169 && p[1] == 254)
    }
}

enum CSV {
    /// RFC 4180 quoting, plus a leading ' on cells a spreadsheet would run as a formula.
    static func field(_ value: String) -> String {
        var s = value
        if let f = s.first, "=+-@\t\r".contains(f) { s = "'" + s }
        if s.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) {
            s = "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    static func document(_ rows: [[String]]) -> String {
        rows.map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }
}
