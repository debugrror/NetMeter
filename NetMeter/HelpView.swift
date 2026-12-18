import SwiftUI

/// First-launch window: where the meter is and how to use it. No permission prompts here; each
/// permission is asked for when its feature is turned on.
struct WelcomeView: View {
    let done: () -> Void
    let openSettings: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("Welcome to NetMeter").font(.title2.bold())
            StatusPreview(mode: .stacked, bits: false, reading: .init(down: 8_420_000, up: 1_240_000))
                .fixedSize().padding(.horizontal, 10).frame(height: 24)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            Text("NetMeter shows your network speed in the menu bar, near the top right of the screen. Click it for today's usage, billing cycles, splits and settings.")
                .multilineTextAlignment(.center)
            Text("If macOS hides the menu bar item, open NetMeter again to get to its settings. Wi-Fi names are optional, and your history stays on this Mac.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack {
                Button("Open Settings") { openSettings() }
                Button("Done") { done() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 420)
    }
}

struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                topic("The meter", "Shows download and upload speed, today's usage, or the current billing cycle's usage. Choose in Display in the menu or in Settings > General. Option-click the meter to switch between speed and usage; Shift-click to switch between bits and bytes per second.")
                topic("What is counted", "Every connection that can reach the internet: Wi-Fi, Ethernet, USB and Thunderbolt adapters, iPhone tethering. A port with no router, like a direct cable to a NAS, is never counted. Local transfers over your normal network (Time Machine, file sharing) are counted, because macOS gives a sandboxed app no way to tell them apart. VPN traffic is counted once, on the network underneath. Usage can differ from your provider's figure, which also counts protocol overhead.")
                topic("Networks", "Each network is recognised by its router, so two places with the same Wi-Fi name stay apart. Wi-Fi names appear once you allow Location access in Settings > General; NetMeter never uses your location. Rename, pause, merge or delete networks in Settings > Networks.")
                topic("Billing cycles and caps", "Give a network the day its billing cycle starts and, if you like, a data cap. The menu shows usage for the current cycle, and you get a notification at 80% and 100% of the cap.")
                topic("Today and resets", "Today's usage starts over automatically at midnight; earlier days are kept in History. Reset Today… in the menu permanently forgets today's usage on all networks.")
                topic("Splits", "Start Split marks a point in time; the menu then shows this Mac's usage since then, for example to measure one download. Start another to begin a new measurement, or Undo Split to go back to the previous one. Splits end at midnight.")
                topic("History and export", "Settings > History charts usage by day for the current billing cycle, or by cycle for the last year, and lists every day. Export CSV… saves the rows shown, with exact byte counts. Clear History… removes all recorded usage.")
                topic("Router monitoring", "Optional. If your router supports SNMP, NetMeter can read its internet interface to show the whole household's usage, recorded as a separate network. Set it up in Settings > Router. It polls only while this Mac is on that network, and is the only time NetMeter sends anything.")
                topic("Privacy", "History stays in NetMeter's container on this Mac. There are no analytics and no accounts.")
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 520, height: 560)
    }

    private func topic(_ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
