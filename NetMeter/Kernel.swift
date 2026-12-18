import Darwin

struct IfSample { var rxBytes, txBytes, rxPackets, txPackets: UInt64 }

enum Kernel {
    /// Exact 64-bit counters for one interface from `net.link.generic.ifdata.<index>.general`.
    /// getifaddrs (32-bit) and NET_RT_IFLIST2 (truncated to 32 bits, 1 KiB steps) are not usable.
    /// Returns nil if the index is gone or now belongs to another interface: a half-attached
    /// interface answers with an all-zero struct, which the name check also rejects.
    static func sample(index: UInt32, name: String) -> IfSample? {
        var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(bitPattern: index), IFDATA_GENERAL]
        var data = ifmibdata()
        var size = MemoryLayout<ifmibdata>.size
        guard sysctl(&mib, UInt32(mib.count), &data, &size, nil, 0) == 0 else { return nil }
        let got = withUnsafeBytes(of: data.ifmd_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard got == name else { return nil }
        let d = data.ifmd_data
        // An interface mid-attach can report all zeros; treat it as absent so the next good read
        // becomes a fresh baseline instead of "reset, then the whole counter is new traffic".
        guard d.ifi_ibytes | d.ifi_obytes | d.ifi_ipackets | d.ifi_opackets != 0 else { return nil }
        return IfSample(rxBytes: d.ifi_ibytes, txBytes: d.ifi_obytes, rxPackets: d.ifi_ipackets, txPackets: d.ifi_opackets)
    }
}
