# Security policy

## Report a vulnerability privately

Use [GitHub private vulnerability reporting](https://github.com/debugrror/NetMeter/security/advisories/new) for NetMeter. You can also open the repository's **Security** tab and choose **Report a vulnerability**.

Please keep details out of public issues, discussions and pull requests. If the reporting option is missing, open an issue asking for private reporting to be enabled. Leave out all vulnerability details.

Include the affected revision, macOS version, build configuration, steps to reproduce and the impact you observed. Use synthetic data where possible. Remove community strings, Wi-Fi names, router addresses and any identifying details from examples or logs.

Please use the private report to coordinate a fix and disclosure. For ordinary bugs, see [Contributing](CONTRIBUTING.md).

## Scope

The initial release is source only. Please check the current `main` branch if you can do so safely. Areas of interest include handling untrusted router replies, sending credentials on the wrong network, exposing local history and opening exported data in a spreadsheet.

## Router monitoring

SNMPv2c sends the community in clear text, starting with **Find Interfaces**. The login Keychain protects the saved community on the Mac. It cannot protect packets in transit. Use a dedicated read-only community on a trusted LAN, restrict router access to the intended clients and leave monitoring off on untrusted networks.
