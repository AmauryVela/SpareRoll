# Security policy

Spare Roll reads your Photos library, writes files to a backup location you choose, can talk to your own Immich server, and runs an optional local MCP server. Security problems in any of these matter.

## Reporting a vulnerability

Report it privately with GitHub's **Report a vulnerability** button (Security tab → Advisories). Please don't open a public issue.

Include what you found, how to reproduce it, the Spare Roll and macOS versions, and the impact you see. You'll get a reply within 7 days. Once a fix ships in a release, the advisory is published with credit, unless you prefer not to be named.

## Supported versions

Only the latest release gets security fixes. The app updates itself (Spare Roll → Check for Updates…).

## Scope

In scope: the app, its bundled scripts, the MCP server and its control socket, update signing, and anything that could expose or delete photos or the backup.
Out of scope: issues in macOS, Photos, Immich or osxphotos themselves (report those upstream), and attacks that already need admin access to your Mac.
