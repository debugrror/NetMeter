# How NetMeter works

NetMeter runs as one sandboxed macOS accessory app. The main queue owns the meter, display and store. The Mac and router follow different sampling paths and share the same daily storage format.

## App and menu bar

[AppDelegate](../NetMeter/App.swift) starts the monitor and installs an AppKit status item. The app has no Dock icon. Reopening it shows Settings so there is a way back in if macOS hides the meter.

[StatusItemController](../NetMeter/StatusItemController.swift) leaves ordinary clicks to the native menu for keyboard navigation and VoiceOver. A local event monitor handles Option-click and Shift-click. Each display mode uses fixed-width, monospaced text so changing rates do not move adjacent items. The controller updates the title only when the text changes. Speed modes read the monitor directly.

AppKit hosts SwiftUI for Settings, Welcome and Help. The app releases these windows on close to keep idle memory use low. Only an open Settings window gets preview updates. [History](../NetMeter/HistoryView.swift) loads rows on demand so a full history query stays out of the one-second update loop.

## From a port to a byte count

1. [NetworkIdentity](../NetMeter/NetworkIdentity.swift) matches SystemConfiguration interfaces with IPv4 or IPv6 services that have a router. This is a proxy for internet access. It skips bridges, bonds and VLANs to avoid counting their members twice. A VPN's underlying hardware port carries the traffic. A file transfer on that same LAN also increments its counters.
2. [Kernel.sample](../NetMeter/Kernel.swift) reads 64-bit byte and packet counters through the IFMIB `sysctl`. The code avoids the 32-bit counters in `getifaddrs` and the truncated readings in `NET_RT_IFLIST2`. The reader checks the interface name against the index and rejects all-zero samples. A reused index or a port still attaching could otherwise turn an old cumulative total into a sudden burst.
3. [Monitor](../NetMeter/Monitor.swift) takes a baseline for each port, then samples about once a second. It accounts for the old network before refreshing links on path changes and wake. A periodic refresh catches missed events. A failed read drops the tracked port. Its next valid initial sample establishes a new baseline.
4. [Counter.delta](../NetMeter/Logic.swift) subtracts successive readings. On a decrease it counts the new value as traffic since a reset, except for a possible 32-bit wrap when the previous value fits in 32 bits and the packet count did not fall. If either direction exceeds 5 GB times the elapsed seconds (minimum one second), the monitor discards both changes and keeps the new baseline.

The monitor adds accepted bytes to the rate before the store checks whether a network is paused. It divides accumulated bytes by elapsed time measured with `ContinuousClock`. A gap of at least three seconds gives a zero rate for that tick to avoid a wake spike. Valid byte changes on unpaused networks still count towards usage. The entire interval goes to the local day of the reading, even across midnight.

## Network identity and delayed attribution

A display name can change or match several places. Instead, [UsageStore](../NetMeter/UsageStore.swift) hashes a database-specific salt, connection type and router signature with SHA-256. The signature includes router hardware address information. The resulting key maps through an alias to a network ID. Wi-Fi and Ethernet start separately. A merge moves aliases and daily usage to the destination so either connection can contribute to one history.

The signature may arrive after traffic starts. The monitor holds bytes by port and day in memory and includes them in today's Mac total. Once it resolves the network, it credits those days. After roughly 30 refreshes without a signature, on disconnect or on normal quit, unresolved bytes go to a shared unidentified record for that connection type.

With Location access, CoreWLAN can supply a Wi-Fi name to replace an automatic label. The database stores names in readable form. Hashing the alias does not anonymise the history.

## Storage and time

SQLite holds one usage row per network and local day. The store accumulates pending changes in memory, updates cached day and cycle totals, and writes the changes in one transaction. The monitor flushes every 60 ticks, before sleep and on normal quit. Failed writes stay pending for another attempt. A crash can lose unsaved readings.

- **Cycles** derive from daily rows at read time. Editing a reset day regroups existing history. Short months clamp the day to their last date. The menu sums each active Mac network once, even if two ports resolve to it.
- **Caps** use download plus upload. On a monitor flush, the app checks the highest threshold reached and records a cycle and threshold marker in preferences to suppress repeats. A jump straight to 100% can skip the 80% alert.
- **Splits** save a timestamp and today's aggregate Mac totals. Subtracting the latest snapshot gives usage since the mark. Merging preserves the aggregate. Deleting a Mac network used today invalidates today's splits, so the store removes them.
- **History** charts a single network by its billing periods. The All Networks chart uses Mac traffic over 30 days or 12 calendar months because billing days can differ and household traffic overlaps the Mac. The table and CSV can include separate router rows. [CSV export](../NetMeter/SettingsView.swift) always reads daily rows for the selected scope, even in cycle view.

## Optional router path

[RouterMonitor](../NetMeter/RouterMonitor.swift) reads a selected WAN interface via SNMPv2c. Discovery walks up to 64 interface descriptions, ranks candidates and leaves the WAN choice to the user. Regular polling checks the original signature key and port. A merged network ID would be too broad because it can represent several routers.

Preferences retain one enrolment, including the address, port name, interface index and household record ID. The community goes in the login Keychain. The client checks the address against local ranges and binds its UDP connection to the chosen interface. The [sandbox entitlements](../NetMeter.entitlements) allow both directions of the UDP flow. These checks do not authenticate the router or encrypt the community.

The client sends one request at a time to UDP port 161 with a three-second timeout. The [codec](../NetMeter/SNMPCodec.swift) bounds BER lengths and limits replies to 128 variable bindings. The client matches request IDs and checks ordered object identifiers for GET replies. Successful polls schedule the next read after ten seconds. Failures clear the baseline and back off from 20 seconds to five minutes.

The monitor prefers 64-bit counters. For 32-bit counters it skips gaps of at least 80% of the estimated wrap time because multiple wraps could be hidden. Falling uptime, changed discontinuity markers or a change of counter width also force a fresh baseline. Accepted changes go to a separate household record, with inbound WAN bytes treated as downloads.

The [tests](../Tests/main.swift) exercise the codec and counter arithmetic. Discovery, polling and WAN accounting on real hardware remain [unverified](ROADMAP.md).
