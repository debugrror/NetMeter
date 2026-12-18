import Foundation

/// SNMPv2c GetRequest/GetNextRequest encoder and Response decoder (BER, RFC 3416): only what
/// router polling needs. Router replies are untrusted input: every length is checked against the
/// buffer and anything unexpected throws.
enum SNMP {
    typealias OID = [UInt32]

    enum Value: Equatable {
        case int(Int64), octets([UInt8]), null, oid(OID), ip([UInt8])
        case counter32(UInt32), gauge32(UInt32), ticks(UInt32), counter64(UInt64)
        case noSuchObject, noSuchInstance, endOfMibView, other(UInt8)

        var unsigned: UInt64? {
            switch self {
            case .counter32(let v), .gauge32(let v), .ticks(let v): UInt64(v)
            case .counter64(let v): v
            case .int(let v) where v >= 0: UInt64(v)
            default: nil
            }
        }

        var text: String? {
            guard case .octets(let b) = self else { return nil }
            return String(decoding: b.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    struct VarBind: Equatable { let oid: OID, value: Value }
    struct Response: Equatable { let requestID: Int32, errorStatus: Int, errorIndex: Int, varBinds: [VarBind] }

    enum Failure: Error, Equatable { case malformed, status(Int), timeout, busy }
    enum PDU: UInt8 { case get = 0xA0, getNext = 0xA1 }

    static func oid(_ s: String) -> OID { s.split(separator: ".").compactMap { UInt32($0) } }

    static func request(_ pdu: PDU, id: Int32, community: String, oids: [OID]) -> Data {
        let binds = oids.flatMap { tlv(0x30, tlv(0x06, encode(oid: $0)) + [0x05, 0x00]) }
        let body = tlv(0x02, encode(int: Int64(id))) + [0x02, 0x01, 0x00, 0x02, 0x01, 0x00] + tlv(0x30, binds)
        return Data(tlv(0x30, [0x02, 0x01, 0x01] + tlv(0x04, Array(community.utf8)) + tlv(pdu.rawValue, body)))
    }

    static func decode(_ data: Data) throws -> Response {
        var r = Reader(bytes: Array(data))
        var msg = try r.nested(0x30)
        guard try msg.integer() == 1 else { throw Failure.malformed } // version: v2c
        _ = try msg.element(0x04) // community: not checked, the request ID is
        var pdu = try msg.nested(0xA2)
        guard let id = Int32(exactly: try pdu.integer()) else { throw Failure.malformed }
        let status = try pdu.integer(), index = try pdu.integer()
        var list = try pdu.nested(0x30)
        var binds: [VarBind] = []
        while !list.atEnd {
            guard binds.count < 128 else { throw Failure.malformed }
            var vb = try list.nested(0x30)
            let name = try decode(oid: vb.element(0x06))
            let (tag, content) = try vb.any()
            binds.append(VarBind(oid: name, value: try value(tag, content)))
            guard vb.atEnd else { throw Failure.malformed }
        }
        guard pdu.atEnd, msg.atEnd, r.atEnd, let s = Int(exactly: status), let i = Int(exactly: index) else { throw Failure.malformed }
        return Response(requestID: id, errorStatus: s, errorIndex: i, varBinds: binds)
    }

    // MARK: BER

    private static func value(_ tag: UInt8, _ c: ArraySlice<UInt8>) throws -> Value {
        switch tag {
        case 0x02: return .int(try signed(c))
        case 0x04: return .octets(Array(c))
        case 0x05: guard c.isEmpty else { throw Failure.malformed }; return .null
        case 0x06: return .oid(try decode(oid: c))
        case 0x40: guard c.count == 4 else { throw Failure.malformed }; return .ip(Array(c))
        case 0x41, 0x42, 0x43:
            guard let v = UInt32(exactly: try unsigned(c)) else { throw Failure.malformed }
            return tag == 0x41 ? .counter32(v) : tag == 0x42 ? .gauge32(v) : .ticks(v)
        case 0x46: return .counter64(try unsigned(c))
        case 0x80: return .noSuchObject
        case 0x81: return .noSuchInstance
        case 0x82: return .endOfMibView
        default: return .other(tag)
        }
    }

    private static func signed(_ c: ArraySlice<UInt8>) throws -> Int64 {
        guard (1...8).contains(c.count) else { throw Failure.malformed }
        var v: Int64 = c.first! & 0x80 != 0 ? -1 : 0
        for b in c { v = v << 8 | Int64(b) }
        return v
    }

    private static func unsigned(_ c: ArraySlice<UInt8>) throws -> UInt64 {
        // Up to 8 value bytes, plus one leading zero that keeps the BER integer positive.
        guard (1...9).contains(c.count), c.count < 9 || c.first == 0 else { throw Failure.malformed }
        return c.reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func decode(oid c: ArraySlice<UInt8>) throws -> OID {
        var arcs: OID = [], v: UInt64 = 0, n = 0
        for b in c {
            v = v << 7 | UInt64(b & 0x7F); n += 1
            guard n <= 5, v <= UInt64(UInt32.max) else { throw Failure.malformed }
            if b & 0x80 == 0 {
                if arcs.isEmpty { arcs = v < 80 ? [UInt32(v / 40), UInt32(v % 40)] : [2, UInt32(v - 80)] } else { arcs.append(UInt32(v)) }
                v = 0; n = 0
            }
        }
        guard n == 0, arcs.count >= 2, arcs.count <= 128 else { throw Failure.malformed }
        return arcs
    }

    private static func encode(oid: OID) -> [UInt8] {
        let arcs = oid.count >= 2 ? [oid[0] * 40 + oid[1]] + oid.dropFirst(2) : [0]
        return arcs.flatMap { arc -> [UInt8] in
            var out = [UInt8(arc & 0x7F)], a = arc >> 7
            while a > 0 { out.insert(UInt8(a & 0x7F) | 0x80, at: 0); a >>= 7 }
            return out
        }
    }

    private static func encode(int v: Int64) -> [UInt8] {
        var bytes = withUnsafeBytes(of: v.bigEndian, Array.init)
        while bytes.count > 1, (bytes[0] == 0 && bytes[1] & 0x80 == 0) || (bytes[0] == 0xFF && bytes[1] & 0x80 != 0) { bytes.removeFirst() }
        return bytes
    }

    private static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        let n = content.count
        let len: [UInt8] = n < 0x80 ? [UInt8(n)] : n < 0x100 ? [0x81, UInt8(n)] : [0x82, UInt8(n >> 8), UInt8(n & 0xFF)]
        return [tag] + len + content
    }

    private struct Reader {
        let bytes: [UInt8]
        var pos = 0, end: Int

        init(bytes: [UInt8]) { self.bytes = bytes; end = bytes.count }
        private init(bytes: [UInt8], pos: Int, end: Int) { self.bytes = bytes; self.pos = pos; self.end = end }

        var atEnd: Bool { pos == end }

        mutating func any() throws -> (UInt8, ArraySlice<UInt8>) {
            guard pos < end else { throw Failure.malformed }
            let tag = bytes[pos]; pos += 1
            guard pos < end else { throw Failure.malformed }
            var len = Int(bytes[pos]); pos += 1
            if len & 0x80 != 0 { // long form, at most 3 length bytes (no indefinite form)
                let count = len & 0x7F
                guard (1...3).contains(count), end - pos >= count else { throw Failure.malformed }
                len = bytes[pos..<pos + count].reduce(0) { $0 << 8 | Int($1) }
                pos += count
            }
            guard len <= end - pos else { throw Failure.malformed }
            defer { pos += len }
            return (tag, bytes[pos..<pos + len])
        }

        mutating func element(_ tag: UInt8) throws -> ArraySlice<UInt8> {
            let (t, c) = try any()
            guard t == tag else { throw Failure.malformed }
            return c
        }

        mutating func nested(_ tag: UInt8) throws -> Reader {
            let c = try element(tag)
            return Reader(bytes: bytes, pos: c.startIndex, end: c.endIndex)
        }

        mutating func integer() throws -> Int64 { try SNMP.signed(element(0x02)) }
    }
}
