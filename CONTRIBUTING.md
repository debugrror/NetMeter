# Contributing to NetMeter

## Report a bug

For vulnerabilities, follow the [private reporting instructions](SECURITY.md).

For other problems, [open an issue](https://github.com/debugrror/NetMeter/issues/new) with the revision, macOS and Xcode versions, steps to reproduce, expected result and actual result. For counting problems, include the connection type, whether a VPN was active and any sleep, wake or network change around the event.

Redact network names, addresses and personal details. Keep community strings, raw databases and unedited usage exports out of reports. For a feature proposal, describe the task you want to accomplish before starting a large change.

## Make a change

1. Start from `main`. Follow the [build instructions](README.md#build-from-source) and read the relevant part of the [architecture guide](docs/ARCHITECTURE.md).
2. Keep the change focused. Follow the surrounding Swift style, use system frameworks and keep calculation code independent of the UI. Call out any proposed changes to dependencies, entitlements or stored data.
3. Add a regression case in [Tests/main.swift](Tests/main.swift) where possible. If a test needs another source file, include it in [Tests/run.sh](Tests/run.sh). The script compiles an explicit file list.
4. Run the tests from the project root and build the app. The script alone does not compile the menu bar, settings or router client.

```sh
Tests/run.sh
```

## Check the affected behaviour

- **Menu bar** — Try small and large values. Check that nearby items stay put as the rate changes. Try Option-click, Shift-click and reopening the app with Settings closed.
- **Counting** — Check a network change, sleep and wake, pause and resume, and a split. Verify that resuming does not add paused traffic.
- **History** — Use disposable data for resets, merges and deletions. Compare daily CSV byte counts with the selected network's totals. Check a billing day of 31 across a short month.
- **Router** — Use synthetic replies for automated tests. Only test hardware you administer on a trusted network. Follow the [SNMP precautions](README.md#optional-router-monitoring) and distinguish codec tests from hardware results.

## Send a pull request

Target `main`. Explain the problem and the change, link any relevant issue, and list checks run and gaps in testing. Include a redacted screenshot for visible changes. Update the relevant documentation if behaviour changes.
