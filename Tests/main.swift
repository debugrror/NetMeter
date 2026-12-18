import Foundation

// Run: Tests/run.sh

// Counter deltas
assert(Counter.delta(prev: 100, cur: 250, prevPackets: 1, curPackets: 2) == 150)
assert(Counter.delta(prev: 5_000_000_000, cur: 1_000, prevPackets: 900, curPackets: 3) == 1_000, "reset above 2^32")
assert(Counter.delta(prev: 4_000_000_000, cur: 700, prevPackets: 900, curPackets: 3) == 700, "reset just under 2^32")
assert(Counter.delta(prev: 4_294_967_000, cur: 704, prevPackets: 900, curPackets: 950) == 1_000, "32-bit wrap")
assert(Counter.delta(prev: 7, cur: 7, prevPackets: 1, curPackets: 1) == 0)

assert(Counter.plausible(1_000_000_000, seconds: 1))
assert(!Counter.plausible(5_233_000_000, seconds: 1), "since-boot counter booked in one tick")
assert(Counter.plausible(50_000_000_000, seconds: 3_600), "long gap after sleep")

// Fixed-width units
for v in [0.0, 0.4, 9.99, 9_994, 9_996, 99_949, 99_951, 999_499, 999_501, 1.5e9, 9.99e11] {
    assert(Units.rate(v, bits: false).count == 9, Units.rate(v, bits: false))
    assert(Units.rate(v, bits: true).count == 9, Units.rate(v, bits: true))
}
assert(Units.rate(999_501, bits: false) == "1.00 MB/s")
assert(Units.rate(12_345_678, bits: false) == "12.3 MB/s")
assert(Units.rate(125_000_000, bits: true) == "1.00 Gbps")
assert(Units.rate(0, bits: false) == "0.00 KB/s")
assert(Units.bytes(34_200_000_000) == "34.2 GB")
assert(Units.bytes(999_000) == " 999 KB")

// Cap input
assert(Units.parseCap(gigabytes: "") == 0 && Units.parseCap(gigabytes: " 200 ") == 200_000_000_000)
assert(Units.parseCap(gigabytes: "1,5") == 1_500_000_000)
for bad in ["abc", "-1", "inf", "nan", "1e300", "2000000"] { assert(Units.parseCap(gigabytes: bad) == nil, bad) }

// Billing cycles
func d(_ s: String) -> Day { Day(s)! }
assert(Cycle.start(of: d("2027-03-15"), resetDay: 1) == d("2027-03-01"))
assert(Cycle.start(of: d("2027-03-04"), resetDay: 5) == d("2027-02-05"))
assert(Cycle.start(of: d("2027-03-30"), resetDay: 31) == d("2027-02-28"), "clamped to short month")
assert(Cycle.start(of: d("2027-03-31"), resetDay: 31) == d("2027-03-31"))
assert(Cycle.start(of: d("2028-03-01"), resetDay: 30) == d("2028-02-29"), "leap year")
assert(Cycle.start(of: d("2027-01-10"), resetDay: 15) == d("2026-12-15"), "year boundary")
assert(d("2027-01-02") < d("2027-10-01") && d("2027-01-02").string == "2027-01-02")

// CSV
assert(CSV.field("Home Wi-Fi") == "Home Wi-Fi")
assert(CSV.field("a,b") == "\"a,b\"")
assert(CSV.field("say \"hi\"") == "\"say \"\"hi\"\"\"")
assert(CSV.field("two\r\nlines") == "\"two\r\nlines\"")
assert(CSV.field("=HYPERLINK(1)") == "'=HYPERLINK(1)")
assert(CSV.document([["a", "b"], ["1", "2"]]) == "a,b\r\n1,2\r\n")

// Day arithmetic and cycle navigation
assert(d("2027-02-28").adding(days: 1) == d("2027-03-01") && d("2028-02-28").adding(days: 1) == d("2028-02-29"))
assert(d("2027-01-01").adding(days: -1) == d("2026-12-31"))
assert(Cycle.next(d("2027-02-28"), resetDay: 31) == d("2027-03-31"), "clamped start moves to the real day")
assert(Cycle.next(d("2027-12-15"), resetDay: 15) == d("2028-01-15"))
assert(Cycle.previous(d("2027-03-31"), resetDay: 31) == d("2027-02-28"))

// Display modes keep a fixed width
for m in DisplayMode.allCases {
    let a = m.text(.init(), bits: false), b = m.text(.init(down: 9e8, up: 5e5, todayRx: 3_400_000_000, todayTx: 12, cycle: 9e11 > 0 ? 900_000_000_000 : 0), bits: true)
    assert(a.count == b.count, "\(m): \(a) vs \(b)")
}
assert(DisplayMode.combined.text(.init(down: 1_000_000, up: 500_000), bits: false) == "⇅ 1.50 MB/s")
assert(DisplayMode(rawValue: "total") == .total, "v1 preference still reads")

// Router counters
assert(RouterCounter.delta(prev: 10, cur: 25, wide: true, seconds: 10, bitsPerSecond: 1e9) == 15)
assert(RouterCounter.delta(prev: 25, cur: 10, wide: true, seconds: 10, bitsPerSecond: 1e9) == nil, "HC restart")
assert(RouterCounter.delta(prev: 4_294_967_000, cur: 704, wide: false, seconds: 10, bitsPerSecond: 1e9) == 1_000, "one wrap")
assert(RouterCounter.delta(prev: 100, cur: 200, wide: false, seconds: 30, bitsPerSecond: 1e9) == nil, "gap may hide a wrap")
assert(RouterCounter.delta(prev: 100, cur: 200, wide: false, seconds: 30, bitsPerSecond: 1e8) == 100)
assert(RouterCounter.isLocal("192.168.1.1") && RouterCounter.isLocal("10.0.0.1") && RouterCounter.isLocal("172.20.0.1") && RouterCounter.isLocal("fe80::1"))
assert(!RouterCounter.isLocal("8.8.8.8") && !RouterCounter.isLocal("172.32.0.1") && !RouterCounter.isLocal("2001:db8::1") && !RouterCounter.isLocal("router.lan"))

// SNMP codec
let sysUpTime = SNMP.oid("1.3.6.1.2.1.1.3.0")
let get: [UInt8] = [0x30, 0x26, 0x02, 0x01, 0x01, 0x04, 0x06] + Array("public".utf8) + [0xA0, 0x19, 0x02, 0x01, 0x01, 0x02, 0x01, 0x00,
    0x02, 0x01, 0x00, 0x30, 0x0E, 0x30, 0x0C, 0x06, 0x08, 0x2B, 0x06, 0x01, 0x02, 0x01, 0x01, 0x03, 0x00, 0x05, 0x00]
assert(SNMP.request(.get, id: 1, community: "public", oids: [sysUpTime]) == Data(get), "GetRequest bytes")
let big = Array(SNMP.request(.getNext, id: 300, community: "", oids: [SNMP.oid("1.3.6.1.2.1.31.1.1.1.6.200")]))
assert(big.count == 39 && big.contains(0xA1) && big.suffix(4) == [0x81, 0x48, 0x05, 0x00], "multi-byte arc, 2-byte request ID")

func response(id: [UInt8], binds: [UInt8], status: UInt8 = 0) -> Data {
    let list: [UInt8] = [0x30, UInt8(binds.count)] + binds
    let pdu: [UInt8] = [0x02, UInt8(id.count)] + id + [0x02, 0x01, status, 0x02, 0x01, 0x00] + list
    let body: [UInt8] = [0x02, 0x01, 0x01, 0x04, 0x01, 0x70, 0xA2, UInt8(pdu.count)] + pdu
    return Data([0x30, UInt8(body.count)] + body)
}
let ticks: [UInt8] = [0x30, 0x0E, 0x06, 0x08, 0x2B, 6, 1, 2, 1, 1, 3, 0, 0x43, 0x02, 0x01, 0x02]
let c64: [UInt8] = [0x30, 0x0F, 0x06, 0x02, 0x2B, 6, 0x46, 0x09, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
let none: [UInt8] = [0x30, 0x06, 0x06, 0x02, 0x2B, 6, 0x80, 0x00]
let r = try! SNMP.decode(response(id: [0x01, 0x2C], binds: ticks + c64 + none))
assert(r.requestID == 300 && r.errorStatus == 0 && r.varBinds.count == 3)
assert(r.varBinds[0] == .init(oid: sysUpTime, value: .ticks(258)))
assert(r.varBinds[1].value.unsigned == UInt64.max && r.varBinds[1].oid == [1, 3, 6])
assert(r.varBinds[2].value == .noSuchObject)
assert(try! SNMP.decode(response(id: [0xFF], binds: [], status: 2)).requestID == -1)
let good = Array(response(id: [1], binds: ticks))
for cut in 1..<good.count { assert((try? SNMP.decode(Data(good.prefix(cut)))) == nil, "truncated at \(cut)") }
var lying = good; lying[1] = 0x7F
assert((try? SNMP.decode(Data(lying))) == nil, "length past the end")
var long = good; long[1] = 0x84
assert((try? SNMP.decode(Data(long))) == nil, "4-byte length form refused")
let tooWide: [UInt8] = [0x30, 0x0F, 0x06, 0x02, 0x2B, 6, 0x46, 0x09, 0x01, 0, 0, 0, 0, 0, 0, 0, 0]
assert((try? SNMP.decode(response(id: [1], binds: tooWide))) == nil, "Counter64 overflow")
let c32Wide: [UInt8] = [0x30, 0x0B, 0x06, 0x02, 0x2B, 6, 0x41, 0x05, 0x01, 0, 0, 0, 0]
assert((try? SNMP.decode(response(id: [1], binds: c32Wide))) == nil, "Counter32 overflow")
assert((try? SNMP.decode(Data(good + [0]))) == nil, "trailing bytes")

// Store: caches, splits, reset, clear, merge (temporary database)
let dbURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("netmeter-test-\(getpid()).sqlite")
defer { try? FileManager.default.removeItem(at: dbURL) }
let store = UsageStore(path: dbURL)
let today = Day.today(), yesterday = today.adding(days: -1)
let a = store.networkID(kind: .wifi, displayName: "Wi-Fi", signature: "sig-a", ssid: nil)
let b = store.networkID(kind: .ethernet, displayName: "Ethernet", signature: "sig-b", ssid: nil)
let router = store.createNetwork(name: "Home router", kind: UsageStore.routerKind)
assert(store.networkID(kind: .wifi, displayName: "Wi-Fi", signature: "sig-a", ssid: nil) == a, "same router, same network")
store.add(network: a, day: today, rx: 100, tx: 10)
store.add(network: a, day: yesterday, rx: 7, tx: 7)
assert(store.usage(on: today)[a]! == (100, 10), "pending counted")
assert(store.flush())
store.add(network: a, day: today, rx: 1, tx: 1)
store.add(network: b, day: today, rx: 50, tx: 5)
store.add(network: router, day: today, rx: 9_000, tx: 900)
assert(store.usage(on: today)[a]! == (101, 11) && store.usage(on: today)[b]! == (50, 5), "cache follows add()")
assert(store.usage(a, from: yesterday, to: today) == (108, 18) && store.usage(a, from: today, to: today) == (101, 11))
assert(store.networks[router]!.isRouter && !store.networks[a]!.isRouter)
store.addSplit(day: today, rx: 151, tx: 16)
store.addSplit(day: today, rx: 160, tx: 20)
store.undoSplit(day: today)
assert(store.splits(on: today).map(\.rx) == [151], "undo removes the latest")
assert(store.merge(b, into: a) && store.networks[b] == nil)
assert(store.usage(on: today)[a]! == (151, 16), "merge folds history")
assert(store.splits(on: today).count == 1, "merge keeps aggregate splits")
assert(store.reset(day: today))
assert(store.usage(on: today)[a] == nil && store.splits(on: today).isEmpty, "reset removes today and its splits")
assert(store.usage(a, from: yesterday, to: yesterday) == (7, 7), "reset keeps earlier days")
assert(store.clearHistory() && store.days().isEmpty && store.networks[a] != nil, "clear keeps networks")
store.networks[a].map { var n = $0; n.paused = true; store.update(n) }
store.add(network: a, day: today, rx: 5, tx: 5)
assert(store.usage(on: today)[a] == nil, "paused network drops bytes")

// Live kernel read
let lo = if_nametoindex("lo0")
assert(Kernel.sample(index: lo, name: "lo0").map { $0.rxPackets > 0 } == true, "lo0 readable")
assert(Kernel.sample(index: lo, name: "en999") == nil, "name mismatch rejected")
assert(Kernel.sample(index: 9_999, name: "lo0") == nil, "missing index")

print("all tests passed")
