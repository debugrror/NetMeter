import Foundation
import Network
import Observation
import Security

/// Optional household usage: reads the router's WAN interface counters over SNMPv2c. Sends
/// nothing until the user enrols a router in Settings, and polls only while the Mac is on the
/// network it was enrolled on, through the port it was enrolled on.
@Observable final class RouterMonitor {
    struct Enrolment: Codable, Equatable {
        var networkKey: String // salted router-signature key, never a merged network's id
        var address: String
        var bsd: String
        var ifIndex: UInt32
        var ifName: String
        var recordID: String // the "Router" network that receives the bytes
    }

    struct Candidate: Identifiable, Hashable {
        var id: UInt32 { index }
        let index: UInt32, name: String, type: Int, octets: UInt64
    }

    enum Status: Equatable { case off, away, waiting, ok(Date), failed(String) }

    private(set) var enrolment: Enrolment? {
        didSet { UserDefaults.standard.set(enrolment.flatMap { try? JSONEncoder().encode($0) }, forKey: "router") }
    }
    private(set) var status = Status.off

    @ObservationIgnored private let monitor: Monitor
    @ObservationIgnored private var client: SNMPClient?
    @ObservationIgnored private var last: (uptime: UInt64, discontinuity: UInt64, rx: UInt64, tx: UInt64, wide: Bool, time: ContinuousClock.Instant)?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var generation = 0

    init(monitor: Monitor) {
        self.monitor = monitor
        enrolment = UserDefaults.standard.data(forKey: "router").flatMap { try? JSONDecoder().decode(Enrolment.self, from: $0) }
        if enrolment != nil { schedule(after: 2) }
    }

    /// The port and router the Mac would enrol right now: the primary port with an identified router.
    var currentLink: Link? { monitor.links.first { $0.signature != nil && $0.router != nil } }

    // MARK: Enrolment

    /// Lists the router's interfaces, busiest likely-WAN first (loopback, Wi-Fi and bridges last).
    func discover(address: String, community: String, link: Link) async throws -> [Candidate] {
        let c = try makeClient(address: address, community: community, bsd: link.bsd)
        defer { c.cancel() }
        var found: [(index: UInt32, descr: String)] = []
        var cursor = OIDs.ifDescr
        while found.count < 64 { // bounded walk
            guard let vb = try await c.send(.getNext, [cursor]).first, vb.oid.count == OIDs.ifDescr.count + 1,
                  Array(vb.oid.prefix(OIDs.ifDescr.count)) == OIDs.ifDescr, vb.oid.lexicographicallyPrecedes(cursor) == false,
                  vb.oid != cursor else { break }
            cursor = vb.oid
            found.append((vb.oid.last!, vb.value.text ?? ""))
        }
        var out: [Candidate] = []
        for f in found {
            let i = f.index
            let v = try await c.send(.get, [OIDs.ifType + [i], OIDs.ifName + [i], OIDs.hcIn + [i], OIDs.hcOut + [i], OIDs.in32 + [i], OIDs.out32 + [i]])
            guard v.count == 6 else { throw SNMP.Failure.malformed }
            let octets = (v[2].value.unsigned ?? v[4].value.unsigned ?? 0) &+ (v[3].value.unsigned ?? v[5].value.unsigned ?? 0)
            let name = [v[1].value.text, f.descr].compactMap { $0 }.first { !$0.isEmpty } ?? "Interface \(i)"
            out.append(Candidate(index: i, name: name, type: Int(v[0].value.unsigned ?? 0), octets: octets))
        }
        let unlikely: Set<Int> = [24, 71, 209] // softwareLoopback, ieee80211, bridge
        return out.sorted { (unlikely.contains($0.type) ? 1 : 0, $1.octets) < (unlikely.contains($1.type) ? 1 : 0, $0.octets) }
    }

    func enrol(address: String, community: String, link: Link, interface c: Candidate) {
        guard let signature = link.signature else { return }
        let store = monitor.store, key = store.key(kind: link.kind, signature: signature)
        // Reuse the household record when re-enrolling the same router.
        let recordID = enrolment.flatMap { $0.networkKey == key && store.networks[$0.recordID] != nil ? $0.recordID : nil }
            ?? store.createNetwork(name: String(localized: "\(monitor.activeNetworks.first?.name ?? link.displayName) (household)"), kind: UsageStore.routerKind)
        Keychain.set(community, account: key)
        enrolment = Enrolment(networkKey: key, address: address, bsd: link.bsd, ifIndex: c.index, ifName: c.name, recordID: recordID)
        restart()
    }

    /// Stops polling and forgets the community; the household history stays.
    func stop() {
        if let e = enrolment { Keychain.delete(account: e.networkKey) }
        enrolment = nil
        restart()
    }

    // MARK: Polling

    private func restart() {
        client?.cancel(); client = nil; last = nil; failures = 0
        generation += 1
        status = enrolment == nil ? .off : .waiting
        if enrolment != nil { schedule(after: 0) }
    }

    private func schedule(after seconds: Double) {
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, qos: .utility) { [weak self] in
            guard let self, g == self.generation else { return }
            Task { await self.poll(g) }
        }
    }

    private func poll(_ g: Int) async {
        guard let e = enrolment else { return }
        // Only on the enrolled network, through the enrolled port: the community never goes elsewhere.
        let store = monitor.store
        guard monitor.links.contains(where: { $0.bsd == e.bsd && $0.signature != nil && store.key(kind: $0.kind, signature: $0.signature) == e.networkKey }) else {
            if status != .away { client?.cancel(); client = nil; last = nil; status = .away }
            return schedule(after: 10)
        }
        do {
            if client == nil { client = try makeClient(address: e.address, community: Keychain.get(account: e.networkKey) ?? "", bsd: e.bsd) }
            let i = e.ifIndex
            let v = try await client!.send(.get, [OIDs.sysUpTime, OIDs.hcIn + [i], OIDs.hcOut + [i], OIDs.in32 + [i], OIDs.out32 + [i],
                                                  OIDs.highSpeed + [i], OIDs.speed + [i], OIDs.discontinuity + [i]])
            guard g == generation else { return }
            try book(v, e)
            failures = 0
            status = .ok(Date())
            schedule(after: 10)
        } catch {
            guard g == generation else { return }
            failures += 1
            last = nil
            status = .failed(Self.describe(error))
            schedule(after: min(10 * pow(2, Double(failures)), 300)) // backoff: 20 s … 5 min
        }
    }

    private func book(_ v: [SNMP.VarBind], _ e: Enrolment) throws {
        guard v.count == 8, let uptime = v[0].value.unsigned else { throw SNMP.Failure.malformed }
        let wide = v[1].value.unsigned != nil && v[2].value.unsigned != nil
        guard let rx = wide ? v[1].value.unsigned : v[3].value.unsigned, let tx = wide ? v[2].value.unsigned : v[4].value.unsigned else {
            throw SNMP.Failure.malformed
        }
        let bps = (v[5].value.unsigned).map { Double($0) * 1e6 }.flatMap { $0 > 0 ? $0 : nil } ?? Double(v[6].value.unsigned ?? 0)
        let disc = v[7].value.unsigned ?? 0, now = ContinuousClock.now
        defer { last = (uptime, disc, rx, tx, wide, now) }
        // A reboot (uptime went back), a counter discontinuity or a change of counter width re-baselines.
        guard let p = last, uptime >= p.uptime, disc == p.discontinuity, wide == p.wide else { return }
        let seconds = (now - p.time) / .seconds(1)
        guard let drx = RouterCounter.delta(prev: p.rx, cur: rx, wide: wide, seconds: seconds, bitsPerSecond: bps),
              let dtx = RouterCounter.delta(prev: p.tx, cur: tx, wide: wide, seconds: seconds, bitsPerSecond: bps),
              Counter.plausible(drx, seconds: seconds), Counter.plausible(dtx, seconds: seconds) else { return }
        monitor.store.add(network: e.recordID, day: .today(), rx: drx, tx: dtx) // router "in" = household download
    }

    private func makeClient(address: String, community: String, bsd: String) throws -> SNMPClient {
        guard RouterCounter.isLocal(address), let iface = monitor.interface(named: bsd) else { throw RouterError.notLocal }
        return SNMPClient(host: address, community: community, interface: iface)
    }

    enum RouterError: Error { case notLocal }

    static func describe(_ error: Error) -> String {
        switch error {
        case SNMP.Failure.timeout: String(localized: "The router did not answer. Check that SNMP is on and the community is right.")
        case SNMP.Failure.status(let s): String(localized: "The router refused the request (SNMP error \(s)).")
        case SNMP.Failure.malformed: String(localized: "The router's reply could not be read.")
        case RouterError.notLocal: String(localized: "Only a router on this Mac's local network can be monitored.")
        default: error.localizedDescription
        }
    }

    private enum OIDs {
        static let sysUpTime = SNMP.oid("1.3.6.1.2.1.1.3.0")
        static let ifDescr = SNMP.oid("1.3.6.1.2.1.2.2.1.2")
        static let ifType = SNMP.oid("1.3.6.1.2.1.2.2.1.3")
        static let speed = SNMP.oid("1.3.6.1.2.1.2.2.1.5")
        static let in32 = SNMP.oid("1.3.6.1.2.1.2.2.1.10")
        static let out32 = SNMP.oid("1.3.6.1.2.1.2.2.1.16")
        static let ifName = SNMP.oid("1.3.6.1.2.1.31.1.1.1.1")
        static let hcIn = SNMP.oid("1.3.6.1.2.1.31.1.1.1.6")
        static let hcOut = SNMP.oid("1.3.6.1.2.1.31.1.1.1.10")
        static let highSpeed = SNMP.oid("1.3.6.1.2.1.31.1.1.1.15")
        static let discontinuity = SNMP.oid("1.3.6.1.2.1.31.1.1.1.19")
    }
}

/// One UDP flow to the router's SNMP port, bound to one interface; one request in flight, 3 s timeout.
final class SNMPClient {
    private let connection: NWConnection
    private let community: String
    private var nextID = Int32.random(in: 1...0x3FFF_FFFF)
    private var waiting: (id: Int32, continuation: CheckedContinuation<[SNMP.VarBind], Error>)?

    init(host: String, community: String, interface: NWInterface) {
        let params = NWParameters.udp
        params.requiredInterface = interface
        connection = NWConnection(host: NWEndpoint.Host(host), port: 161, using: params)
        self.community = community
        connection.start(queue: .main)
        receive()
    }

    func cancel() {
        connection.cancel()
        finish(waiting?.id ?? 0, .failure(SNMP.Failure.timeout))
    }

    /// For GET, the reply must name exactly the requested objects, in order.
    func send(_ pdu: SNMP.PDU, _ oids: [SNMP.OID]) async throws -> [SNMP.VarBind] {
        guard waiting == nil else { throw SNMP.Failure.busy }
        nextID = nextID == Int32.max ? 1 : nextID + 1
        let id = nextID
        let packet = SNMP.request(pdu, id: id, community: community, oids: oids)
        let binds = try await withCheckedThrowingContinuation { (c: CheckedContinuation<[SNMP.VarBind], Error>) in
            waiting = (id, c)
            connection.send(content: packet, completion: .contentProcessed { [weak self] error in
                guard let error else { return }
                MainActor.assumeIsolated { self?.finish(id, .failure(error)) }
            })
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.finish(id, .failure(SNMP.Failure.timeout)) }
        }
        if pdu == .get, binds.map(\.oid) != oids { throw SNMP.Failure.malformed }
        if pdu == .getNext, binds.count != oids.count { throw SNMP.Failure.malformed }
        return binds
    }

    private func receive() {
        connection.receiveMessage { [weak self] data, _, _, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Replies to other request IDs (late or spoofed) are dropped.
                if let data, let r = try? SNMP.decode(data), let w = self.waiting, r.requestID == w.id {
                    self.finish(w.id, r.errorStatus == 0 ? .success(r.varBinds) : .failure(SNMP.Failure.status(r.errorStatus)))
                }
                if error == nil { self.receive() }
            }
        }
    }

    private func finish(_ id: Int32, _ result: Result<[SNMP.VarBind], Error>) {
        guard let w = waiting, w.id == id else { return }
        waiting = nil
        w.continuation.resume(with: result)
    }
}

/// The SNMP community, kept in the login keychain: never in the database, defaults or logs.
enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "NetMeter router community", kSecAttrAccount as String: account]
    }

    static func set(_ secret: String, account: String) {
        delete(account: account)
        var q = query(account)
        q[kSecValueData as String] = Data(secret.utf8)
        let status = SecItemAdd(q as CFDictionary, nil)
        if status != errSecSuccess { NSLog("NetMeter: keychain write failed (%d)", status) }
    }

    static func get(account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func delete(account: String) { SecItemDelete(query(account) as CFDictionary) }
}
