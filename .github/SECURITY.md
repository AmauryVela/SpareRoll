# Security policy

Spare Roll reads your Photos library, writes files to a backup location you choose, can talk to your own Immich server, and runs an optional local MCP server. Security problems in any of these matter.

## Reporting a vulnerability

Report it privately at https://github.com/AmauryVela/SpareRoll/security/advisories/new (the **Report a vulnerability** button in the Security tab). Please don't open a public issue.

Include what you found, how to reproduce it, the Spare Roll and macOS versions, and the impact you see. You'll get a reply within 7 days. Once a fix ships in a release, the advisory is published with credit, unless you prefer not to be named.

## Disclosure timeline

1. Acknowledgment within 7 days of your report.
2. Assessment and a fix plan within 30 days, shared with you in the advisory.
3. Fixed release, then the advisory and a CVE (if warranted) are published. We aim to disclose within 90 days of the report, sooner once a fix ships. Please keep the issue private until then.

## Supported versions

Only the latest release gets security fixes. The app updates itself (Spare Roll → Check for Updates…).

## Scope

In scope: the app, its bundled scripts, the MCP server and its control socket, update signing, and anything that could expose or delete photos or the backup.
Out of scope: issues in macOS, Photos, Immich or osxphotos themselves (report those upstream), and attacks that already need admin access to your Mac.
