<img src="docs/images/icon.png" width="96" height="96" alt="NetMeter icon">

# NetMeter

See live speeds in the macOS menu bar and track data usage by network.

## Features

- Show download and upload speeds stacked, side by side or combined. Option-click to switch between speed and usage. Shift-click to switch between bits and bytes per second.
- Display today's downloads, uploads or total, or the current billing cycle's usage.
- Rename, pause or merge networks. Set a billing day and optional cap for each, with alerts at 80% and 100%.
- Choose **Start Split** to measure Mac usage since a specific moment. Undo the last split or start another. Splits end at midnight.
- Chart usage by day or billing cycle. Export daily byte counts as CSV for one network or all networks.
- Track household usage separately with [optional router monitoring](#optional-router-monitoring).
- Start NetMeter automatically with **Open at login**.

<img src="docs/images/settings-general.png" width="660" alt="General settings showing a one-line speed preview in bits per second, login options and Wi-Fi name access">

## Requirements

- Apple silicon only (`arm64`). The deployment target is macOS 14 or later. The app has run only on macOS 27 so far. **macOS 14 is untested.**
- Xcode with the macOS SDK. Built with Xcode 27.3 using Swift, AppKit and SwiftUI. No third-party dependencies.

## Build from source

There is no signed or notarised download. Unpack the [source ZIP from main](https://github.com/debugrror/NetMeter/archive/refs/heads/main.zip).

**In Xcode**, open `NetMeter.xcodeproj`, select the **NetMeter** scheme and **My Mac**, then choose **Product > Run**.

**In Terminal**, run these commands from the project root with Xcode selected as the developer directory.

```sh
xcodebuild -project NetMeter.xcodeproj -scheme NetMeter \
  -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath ./DerivedData build
open DerivedData/Build/Products/Release/NetMeter.app
```

Look for the meter in the menu bar. NetMeter has no Dock icon. If the meter is hidden, open NetMeter again to bring up Settings.

## Run the tests

```sh
Tests/run.sh
```

The script compiles Swift assertions with `swiftc`, uses a temporary SQLite database and reads live loopback counters. It requires readable `lo0` counters with at least one received packet. Success prints `all tests passed`.

## How counting works

NetMeter samples byte counters about once a second on hardware ports with a router. The first reading sets a baseline. Only changes while NetMeter is running count.

- **Local transfers** over routed Wi-Fi or Ethernet count, including network backups. A direct cable without a router is skipped. VPN traffic counts once on the underlying port.
- **Today** covers this Mac across networks since local midnight. **Reset Today** erases today's usage and splits across all networks.
- **Current Cycle Usage** sums the cycles of connected Mac networks only. A billing day of 31 moves to the last day of shorter months. Units are decimal (1 GB = 1,000,000,000 bytes).
- **Pause Metering** drops new usage for that network. Live speed still includes its traffic.

Your provider's totals can differ because interface counters include local traffic. Network changes and missed readings can also affect accuracy.

## Privacy

NetMeter reads counters without inspecting packet contents. It has no accounts or analytics. Only optional router discovery and polling send network requests.

History stays in `Library/Application Support/NetMeter/usage.sqlite` inside the app's sandbox container. NetMeter recognises networks by a salted hash of the connection type and router signature. It stores names, including available Wi-Fi names, locally and includes them in CSV exports.

**Clear History** removes usage and splits for every network, even with a filter selected. It keeps networks, names and settings. Use **Settings > Networks** to delete a network.

## Permissions

Basic metering works without enabling these options.

| Permission | When it is used |
| --- | --- |
| Location | **Allow Wi-Fi Names** lets NetMeter read the Wi-Fi name. It does not request coordinates. Without access, you can name networks yourself. |
| Notifications | Saving a positive data cap requests permission for usage alerts. |
| Local Network | macOS may ask when you contact a router for SNMP. |
| File access | **Export CSV** writes to the destination you choose in the save panel. |

## Optional router monitoring

**Experimental and off by default.** The SNMP codec has unit tests. Router monitoring has never been tried on real router hardware.

**SNMPv2c sends the community string unencrypted**, including during discovery. Use a dedicated read-only community only on a trusted local network and a router you administer. Keep SNMP off the public internet.

1. Enable SNMPv2c on the router. In **Settings > Router**, check its local address and enter the community.
2. Choose **Find Interfaces**. Check which interface connects to your provider (WAN) before accepting the suggestion.
3. Choose **Start Monitoring**. NetMeter normally polls every 10 seconds on the enrolled network and port. Gaps can leave household totals incomplete.

The router's counters cover traffic across that interface for the household. NetMeter keeps them separate from this Mac's totals. It saves the address and interface in preferences and the community in the login Keychain. **Stop Monitoring** keeps household history.

## Project layout

| Path | Contents |
| --- | --- |
| [NetMeter/](NetMeter/) | App, menu bar, settings, sampling, storage and SNMP |
| [NetMeter.xcodeproj](NetMeter.xcodeproj/) and [NetMeter.entitlements](NetMeter.entitlements) | Build settings and sandbox permissions |
| [Tests/](Tests/) | Standalone Swift assertions and runner |
| [Design/](Design/) and [docs/](docs/) | Icon source, images, [architecture](docs/ARCHITECTURE.md) and [roadmap](docs/ROADMAP.md) |

## Status

Initial source release. The interface is English only. The bundle identifier is still the placeholder `com.example.NetMeter`.

On one Mac, memory use was about 14 MB with no window open and CPU use was about 2% while showing live speed. Results may vary.

## Contributing

See [Contributing](CONTRIBUTING.md) for bug reports and pull requests, [Security](SECURITY.md) for private reports and the [changelog](CHANGELOG.md) for release notes.

## Licence

[MIT](LICENSE) © 2026 debugrror
