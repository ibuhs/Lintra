# Security policy

## Supported versions

We review security reports against the current `main` branch and the latest published release. If you found an issue in an older build, include the version or commit you tested.

## Report a vulnerability

Use GitHub’s [private vulnerability reporting form](https://github.com/ibuhs/Lintra/security/advisories/new) to reach the Lintra maintainers. If the form is unavailable, use [GitHub Issues](https://github.com/ibuhs/Lintra/issues/new) to ask for a private contact and share the details only after you receive a reply. Use Issues for ordinary bugs and feature requests.

Report security issues involving Lintra’s pairing records and JIT helper, embedded or external VPN connection, guest image downloads and disk imports, or isolation between a guest and the host device. If the issue also affects an upstream project, include the affected component and version if known.

- Include the Lintra version or commit, device model, iOS or iPadOS version, guest OS and version if applicable, and whether you used the embedded or external VPN build.
- Describe what happened, the potential impact, and how maintainers can verify it on a device and guest they control.
- Share only redacted logs or screenshots. Omit pairing records, pairing PINs, passwords, tokens, device identifiers, provisioning profiles, and full guest disk images.

Keep technical details private while maintainers investigate. Maintainers may ask follow-up questions and coordinate disclosure through a GitHub security advisory.
