<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/icon-dark.png"><img src="docs/icon-light.png" width="160" alt="Spare Roll icon"></picture></p>

<h1 align="center">Spare Roll</h1>

<p align="center">Back up your iCloud Photos library to a disk, NAS or folder you own.</p>

Spare Roll is a macOS app that backs up the original photos and videos of your Photos (iCloud) library to a disk, NAS share or folder you own, one file per item, and keeps track of what is already saved. Nothing is ever deleted from Photos by the backup.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/list-dark.png"><img src="docs/screenshots/list-light.png" alt="Spare Roll main window: list of photos and videos to back up"></picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/grid-dark.png"><img src="docs/screenshots/grid-light.png" alt="Spare Roll main window: grid view of photos and videos"></picture>

List view and grid view of the main window.

[Español](README.es.md)

## Features

- Scans your Photos library and shows what still needs a copy.
- Backs up the original of every item with its original name and date, downloading iCloud-only items with progress.
- Verifies every copy (exact size and SHA-256) and never overwrites or merges files.
- Pause, resume and retry an export queue; optional automatic daily backup from the menu bar.
- Compare an old drive or folder against your backup to see what is already saved.
- RAW + JPEG handling, including replacing a RAW-only photo with a JPEG.
- Optional: sync your albums and tags to your own Immich server.
- Optional: an MCP server so Claude or another MCP client can ask about your backup and pause or resume it (off by default).
- English and Spanish.

## Requirements

- macOS 15 or later.
- Direct-download build: [osxphotos](https://github.com/RhetTbull/osxphotos) installed with `pipx install osxphotos`.
- Permissions the app asks for:
  - **Photos**: to download your originals from iCloud.
  - **Full Disk Access** (direct-download build only): osxphotos reads the Photos database directly.
  - **Automation**: to copy a photo's title, caption and keywords when Replace with JPEG creates the new photo.

## Install

Download the latest DMG from the [Releases page](https://github.com/AmauryVela/SpareRoll/releases/latest), open it and drag Spare Roll to Applications.

## Build from source

```
brew install xcodegen
xcodegen generate
scripts/test.sh     # unit tests (output filtered to failures and totals)
scripts/lint.sh     # swift format, Python syntax, string catalogs
```

The Xcode project is generated from `project.yml`. To sign with your own Apple team, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` (gitignored) and set `DEVELOPMENT_TEAM`; without it the build is unsigned or ad hoc. See `.github/CONTRIBUTING.md` for the engineering rules.

## Privacy

Spare Roll collects no data and has no analytics. Everything stays on your Mac and on the backup location you pick. Network traffic: the update check (Sparkle reads the release feed on GitHub; you can turn automatic checks off) and, if you set one up, your own Immich server. Optional and off by default: "Back up the list to iCloud Drive" in Settings keeps a copy of the list (not your photos) in iCloud Drive > Spare Roll. The MCP server is off by default and only listens on a local socket for your own user.

## Uninstall

Quit Spare Roll and drag it to the Trash. Backed-up files are never touched. Its list and logs live in `~/Library/Application Support/SpareRoll` and `~/Library/Logs/SpareRoll`; delete them if you want a clean slate.

## Contributing

See [.github/CONTRIBUTING.md](.github/CONTRIBUTING.md). Security issues: [.github/SECURITY.md](.github/SECURITY.md).

## Acknowledgments

Spare Roll uses [Sparkle](https://sparkle-project.org) (for updates in the downloaded app) and calls [osxphotos](https://github.com/RhetTbull/osxphotos) by Rhet Turnbull (installed separately, not bundled). Both are MIT licensed; see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). The licenses are also in the app: About → Open-source licenses.

## License

[MIT](LICENSE), Copyright (c) 2026 Amaury Vela.

## MCP server

`scripts/photos_tracker_mcp.py` is an [MCP](https://modelcontextprotocol.io) server (stdio, Python 3 standard library only, nothing to install). It lets Claude or any MCP client ask about your backup. It reads the tracker database, the activity log, the export error log and the app's settings, and writes nothing itself. The only actions are `pause_export` and `resume_export`: they send one JSON line (`{"cmd":"pause"}` or `resume`) to a Unix socket, `control.sock`, in the app's Application Support folder, which pauses or resumes the export queue you already started. The socket file is mode 0600 and the app also checks that the connecting process runs as your user, so only your own processes can reach it; web pages cannot. If the app isn't running the tools say so; they never launch it.

**Off by default.** Turn it on in Spare Roll → Settings → Advanced → MCP Server → "Allow the MCP server" (defaults key `mcpEnabled`). While it's off the app does not listen and every tool, read-only ones too, answers that the MCP server is turned off. Turning it on or off applies at once, no relaunch. They cannot start exports, add items, back up or delete anything, and they report the resulting paused state.

Tools:
- `status`: export queue length, paused flag, whether the destination is reachable, last sync, totals (items, exported, pending, bytes).
- `pending_summary`: items still to back up, by kind (video, photo, raw_jpeg), plus the largest.
- `recent_activity`: the last entries of the activity log.
- `recent_errors`: the last lines of the export error log.
- `search_items`: find items by filename; shows size, exported flag and export path.
- `breakdown`: backed up vs pending in items and GB, by year, kind or album.
- `album_status`: one album's backed up vs pending and its largest pending items.
- `library_health`: backed-up items missing their RAW or Live Photo video, files without sha256, failed items still pending.
- `last_verify`: the latest Verify log summarized (problems by kind, examples).
- `replace_candidates`: what Replace with JPEG could handle and the iCloud GB it would free (information only).
- `auto_backup`: automatic backup on/off, last run, next due and what blocks it.
- `added_since`: items first seen on or after a date.
- `pause_export` and `resume_export`: pause or resume the queue you already started (through the socket) and return the app's answer: paused state and queue length.

Add it to Claude Code:

```
claude mcp add photos-tracker -- python3 /path/to/scripts/photos_tracker_mcp.py
```

Add it to Claude Desktop (`~/Library/Application Support/Claude/claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "photos-tracker": {
      "command": "python3",
      "args": ["/path/to/scripts/photos_tracker_mcp.py"]
    }
  }
}
```

Once the app is installed, the script is bundled at `"/Applications/Spare Roll.app/Contents/Resources/photos_tracker_mcp.py"` (quote it: the name has a space); use that path. Set `PHOTOS_TRACKER_DB` to read a different database (the socket is looked up next to it, or at `PHOTOS_TRACKER_CONTROL_SOCKET`).
