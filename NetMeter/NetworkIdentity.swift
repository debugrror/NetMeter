import CoreLocation
import CoreWLAN
import Foundation
import SystemConfiguration

enum LinkKind: String { case wifi = "Wi-Fi", ethernet = "Ethernet", other = "Other" }

/// A hardware port that currently has a router, i.e. can reach the internet.
struct Link: Equatable {
    let bsd: String
    let kind: LinkKind
    let displayName: String
    /// "IPv4.Router=…;IPv4.RouterHardwareAddress=…" once the router's MAC is known; nil before that.
    let signature: String?
    /// The router's address (IPv4 preferred); used only to poll an enrolled router.
    var router: String? = nil
}

enum NetworkIdentity {
    /// Ports from System Settings' list (so lo0, utun, awdl, llw, anpi and the like never appear),
    /// minus Bridge/Bond/VLAN, whose members are listed too. Ports with no router are skipped, so a
    /// direct cable to a NAS or another Mac is never counted.
    static func currentLinks() -> [Link] {
        var ports: [String: (kind: LinkKind, name: String)] = [:]
        let skip = ["Bridge", kSCNetworkInterfaceTypeBond as String, kSCNetworkInterfaceTypeVLAN as String] // no public Bridge constant
        for iface in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
            guard let bsd = SCNetworkInterfaceGetBSDName(iface) as String?,
                  let type = SCNetworkInterfaceGetInterfaceType(iface) as String?, !skip.contains(type) else { continue }
            let kind: LinkKind = type == kSCNetworkInterfaceTypeIEEE80211 as String ? .wifi
                : type == kSCNetworkInterfaceTypeEthernet as String ? .ethernet : .other
            ports[bsd] = (kind, SCNetworkInterfaceGetLocalizedDisplayName(iface) as String? ?? bsd)
        }

        guard let store = SCDynamicStoreCreate(nil, "NetMeter" as CFString, nil, nil),
              let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv[46]" as CFString) as? [String]
        else { return [] }
        var routed: [String: String] = [:] // bsd -> signature ("" until the router MAC is known)
        var routers: [String: String] = [:]
        for key in keys {
            guard let d = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  let bsd = d["InterfaceName"] as? String, ports[bsd] != nil, let router = d["Router"] as? String else { continue }
            let sig = d["NetworkSignature"] as? String ?? ""
            if sig.contains("RouterHardwareAddress") || routed[bsd] == nil { routed[bsd] = sig }
            if key.hasSuffix("IPv4") || routers[bsd] == nil { routers[bsd] = router }
        }
        return routed.keys.sorted().map { bsd in
            let sig = routed[bsd]!
            return Link(bsd: bsd, kind: ports[bsd]!.kind, displayName: ports[bsd]!.name,
                        signature: sig.contains("RouterHardwareAddress") ? sig : nil, router: routers[bsd])
        }
    }

    /// The Wi-Fi network name. macOS returns nil unless the user allowed Location access.
    static func ssid(for link: Link) -> String? {
        guard link.kind == .wifi, ![.notDetermined, .denied, .restricted].contains(CLLocationManager().authorizationStatus) else { return nil }
        return CWWiFiClient.shared().interface(withName: link.bsd)?.ssid()
    }
}
