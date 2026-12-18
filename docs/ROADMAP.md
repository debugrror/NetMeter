# NetMeter roadmap

## Publish the source

- Verify the [Xcode and command-line builds](../README.md#build-from-source) from a clean source copy on Apple silicon. Use Xcode 27.3 and macOS 27 as the starting point. Launch each build and check the menu, Settings and reopening the app.
- Run `Tests/run.sh` on a Mac with readable loopback counters and confirm it prints `all tests passed`. Check that the script is executable in the source archive.
- Review the public files for personal data and local Xcode settings. Check the images and relative links in the rendered README.
- Publish `debugrror/NetMeter` with `main` as the default branch and the MIT licence. Enable GitHub private vulnerability reporting and verify the link in [SECURITY.md](../SECURITY.md) before announcing the repository.
- Keep the initial release source only. The interface is English only. There is no signed or notarised download.

## Verify compatibility and counting

The deployment target is macOS 14, but the app has run only on macOS 27. Start with **macOS 14 on Apple silicon**. Record the macOS version, build configuration and results for each check.

- Test first launch, menu bar visibility, keyboard navigation, login registration and opening Settings. Try both allowing and denying Wi-Fi name access and notifications.
- Compare byte changes with interface counters during a known transfer. Include a routed LAN transfer, a direct link without a router, a VPN and simultaneous Wi-Fi and Ethernet.
- Check network attribution after sleep, reconnection and a router change. Look for spikes, missing bytes or duplicate totals. Check local midnight, a short billing month and cap alerts.
- With disposable data, check pause, split, undo, merge, reset and deletion. Reopen the app and compare saved daily rows with a CSV export.

## Validate router monitoring

SNMPv2c monitoring is experimental. Codec and counter tests exist. **No real router has been tested.**

1. Use a router you administer on a trusted LAN with a dedicated read-only community. Follow the [security guidance](../SECURITY.md#router-monitoring). Verify discovery and WAN selection against the router's own interface list.
2. Compare download and upload changes with the router's WAN counters. Check both 64-bit and 32-bit counters where available. Confirm household traffic stays out of Mac totals.
3. Check timeouts, reboots, sleep, leaving the network and returning on a different port. Verify polling stops when the enrolled network or port is absent. Check that **Stop Monitoring** removes the saved community and keeps history.
4. Record the router model, firmware, counter width and any gaps. Keep addresses, community strings and raw captures private.

## Before distributing binaries

Keep the bundle identifier `com.debugrror.NetMeter` stable. Changing it gives the app a new sandbox container, so saved history, preferences, Keychain access, permissions and login registration do not carry over. Forks that distribute builds should use their own identifier.

If downloadable builds are offered, sign and notarise them, then verify a fresh installation and an upgrade on the macOS versions claimed for that release.
