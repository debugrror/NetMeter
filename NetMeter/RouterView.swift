import SwiftUI

/// Router monitoring: off until the user enrols a router they administer.
struct RouterPane: View {
    let model: SettingsModel
    let router: RouterMonitor
    @State private var address = ""
    @State private var community = "public"
    @State private var candidates: [RouterMonitor.Candidate] = []
    @State private var choice: UInt32?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Text("NetMeter can also read your router's internet interface counters over SNMP, to show usage for the whole household: every device, not just this Mac. Household usage is kept as its own network and never added to this Mac's totals.")
                Text("Turn on SNMP (v2c) in your router's settings and use a read-only community. SNMP v2c sends the community unencrypted on your local network. NetMeter polls every 10 seconds, only while this Mac is on the network you set it up on.")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)

            if let e = router.enrolment {
                Section("Monitoring") {
                    LabeledContent("Router", value: e.address)
                    LabeledContent("Interface", value: e.ifName)
                    LabeledContent("Status", value: statusText)
                    if let name = model.store.networks[e.recordID]?.name {
                        LabeledContent("Recorded as", value: name)
                    }
                    Button("Stop Monitoring") { router.stop() }
                    Text("Stopping keeps the household history; delete it in Networks if you no longer want it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if let link = router.currentLink {
                Section("Set Up") {
                    TextField("Router address", text: $address)
                    SecureField("Community", text: $community)
                    HStack {
                        Button("Find Interfaces") { Task { await find(link) } }
                            .disabled(busy || address.isEmpty)
                        if busy { ProgressView().controlSize(.small) }
                    }
                    if let error { Text(error).font(.caption).foregroundStyle(.red) }
                    if !candidates.isEmpty {
                        Picker("Internet interface", selection: $choice) {
                            ForEach(candidates) { c in
                                Text("\(c.name) (\(Units.bytes(c.octets).trimmed) so far)").tag(UInt32?.some(c.index))
                            }
                        }
                        Text("The busiest likely interface is suggested. Choose the one that connects to your internet provider.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Start Monitoring") {
                            guard let c = candidates.first(where: { $0.index == choice }) else { return }
                            router.enrol(address: address.trimmingCharacters(in: .whitespaces), community: community, link: link, interface: c)
                            model.reload()
                        }
                        .disabled(choice == nil)
                    }
                }
            } else {
                Section {
                    Text("Connect to the network whose router you want to monitor.").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { if address.isEmpty { address = router.currentLink?.router ?? "" } }
    }

    private var statusText: String {
        switch router.status {
        case .off: String(localized: "Off")
        case .away: String(localized: "Waiting for its network")
        case .waiting: String(localized: "Connecting…")
        case .ok(let d): String(localized: "Updated \(d.formatted(date: .omitted, time: .standard))")
        case .failed(let message): message
        }
    }

    private func find(_ link: Link) async {
        busy = true; error = nil; candidates = []
        defer { busy = false }
        do {
            candidates = try await router.discover(address: address.trimmingCharacters(in: .whitespaces), community: community, link: link)
            choice = candidates.first?.index
            if candidates.isEmpty { error = String(localized: "The router answered but listed no interfaces.") }
        } catch {
            self.error = RouterMonitor.describe(error)
        }
    }
}
