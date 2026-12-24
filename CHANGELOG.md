# Changelog

What each installed version changed. Newest first. Each version is a git tag (`vX.Y`).

## v1.4 (2026-12-23)
- Backing up to a slow or stalled network share no longer freezes the whole app: the file-name reservation lock is no longer held while the share is being checked or renamed.

## v1.3 (2026-12-23)
- "Open Immich Settings" on the Immich error card now opens Settings on the Immich tab, and Open Backup Settings and the menu bar Settings item open the window reliably.
- Immich: optional "Away from home" server address (for example a Tailscale name). Syncing tries your home address first and falls back to it when you're away.

## v1.2 (2026-12-12)
- Optional "Back up the list to iCloud Drive" in Settings > Backup: off for new users, on if you already had the iCloud copy. The iCloud Drive folder is now "Spare Roll", with the app icon.
- History entries are saved on the very first run, before the data folder exists.
- Builds with Xcode 26 as well as Xcode 27.

## v1.1 (2026-12-12)
- Settings redesigned: Backup Location on top with Show in Finder, "What to Back Up" with separate photo and video size limits, Simultaneous Copies 1/2/4/8, RAW + JPEG choice, shorter footnotes.
- RAW + JPEG sheet: "We found N RAW + JPEG pairs", keep both or decide later.
- Immich: "What does Update Immich do?", Copy Required Permissions, and Disconnect Immich (asks first; off while syncing).
- About links the open-source licenses (Sparkle, osxphotos).
- The app bundles only the scripts it runs.

## v1.0 (2026-12-12)
- Spare Roll 1.0: the redesign, the new name and automatic updates are complete.
- About shows what the app does, who made it, the source code link, privacy and open-source credits.

## v0.84 (2026-12-12)
- The app is now Spare Roll underneath too: new app name, bundle ID, data and log folders. On first launch it copies your list, logs and settings from Photos Tracker, checks the copy, and leaves the old data untouched. macOS asks again for Full Disk Access, Photos and Automation.
- Automatic updates with Sparkle: "Check for Updates…" in the app menu and in Settings > General.
- README screenshots; the release DMG is named Spare Roll.

## v0.83 (2026-12-11)
- Redesign finished across the app: toolbar title with "N to back up", new status words and symbols, Old Drives in the sidebar, a Videos row, sizes with fixed decimals.
- Table: dates read "Sep 18, 2026", Type shows Live Photo / RAW + JPEG / Screenshot, bigger rows; Duration, iCloud and Backed Up can be hidden from the header or View > Columns.
- Tasks: one row per backup with speed and time left, Pause and Stop; the files are under "Show Files". A file can no longer stay stuck on "Verifying and saving…".
- Backup Trash opens a window with every file, when it expires, Restore and Empty. Also in the Backup menu.
- Replace, Check results, Old Drives, History and Statistics redesigned.
- Grid: a backed-up tile shows the backup location icon instead of a check. List view shows a small thumbnail.
- Status filter with icons; Replace with JPEG only shows when it applies.
- Safer backups: file dates are best-effort on shares that refuse them, faster "already on disk" check, DB saved to disk before swapping.
- New app icon.

## v0.82 (2026-12-11)
- Grid view: a List/Grid switch in the toolbar (⌘1/⌘2) shows square thumbnails like Photos, with three sizes (⌘+/⌘−), a status symbol per tile, video/RAW/Live badges, a Sort menu shared with the table and the same context menu. Thumbnails come only from pictures already on this Mac, never downloaded from iCloud.
- Scanning works again on macOS versions where the system Photos library can't be detected: it uses the default library, and stops with a clear message if another library is open.
- New app icon on a teal background.
- Tests and Debug builds no longer read the Immich key from the Keychain, so no more Keychain prompts.

## v0.80 (2026-12-08)
- The Activity window has a "Clear…" button that empties the log after an "are you sure?" alert; photos and backups aren't affected.

## v0.79 (2026-12-08)
- Photos in Photos' Recently Deleted show "In Recently Deleted" instead of Pending and aren't exported; they count as deleted only once purged.
- Photos sent in Messages that were never saved to the library show "Shared with You — not saved to library", have their own "Shared with You" filter, and no longer count as pending or fail export.
- An unknown size shows "—" instead of "Zero KB".

## v0.78 (2026-12-08)
- New Settings → Immich option "Sync to Immich after each backup" (off by default): after a backup that exported files, the app asks Immich to scan the library, syncs about 2 minutes later, and retries once 10 minutes later if some files weren't found yet. Quiet: no sound, no notification.
- Sidebar Drives rows show a round ⓧ button on hover to remove a saved analysis (the drive itself is never touched).

## v0.77 (2026-12-04)
- Sync to Immich tags photos you deleted from Photos (still on the backup disk, not replaced, not in the Trash) with a red "Deleted from Photos" tag, and removes it if the photo comes back. Own Settings toggle, on by default.

## v0.76 (2026-12-02)
- Media-type tags in Immich are top-level ("Selfies", "Live Photos"…, no "Media Type" parent), and the ones the app creates are blue; a color you change in Immich is kept.
- Sync to Immich shows real progress in the side panel: each phase and tag with counts ("Tagging Live Photos: 120 of 300"), a bar that advances through the whole run, a row per tag that changed, and unchanged albums and tags grouped into one row.

## v0.75 (2026-12-02)
- Sync to Immich tags photos by media type, like Photos' Media Types: "Media Type/Selfies", "Live Photos", "Portrait", "Panoramas", "Time-lapse", "Slo-mo", "Bursts", "Screenshots", "Screen Recordings", "Animated", "RAW", "RAW + JPEG". The tags mirror Photos; only those tags are touched. Settings toggle, on by default; turning it off leaves the tags as they are. The API key needs tag.read, tag.create and tag.asset.
- "Show files" on the Immich "not found" row opens the list, with a Copy button.

## v0.74 (2026-12-02)
- Sync to Immich shows its progress and result in the side panel (album by album, not-found list you can copy) and has its own toolbar button when Immich is set up; the completion sound is back.
- Immich favorites and albums now mirror Photos: unfavoriting or removing a photo from an album in Photos does the same in Immich, and albums the app created are deleted once empty. Only photos that come from your Photos library are touched, and a run that would remove a lot at once (more than 500, or more than 50 and over 20%) skips removals and warns instead.

## v0.73 (2026-12-01)
- Sync Albums to Immich reads the whole Immich library: it stopped after the first 1,000 assets, so most photos were "not found". The result now shows under the button (with how many assets were read from Immich and a hint when the path looks wrong) instead of only a sound.
- Sync Albums to Immich also marks your Photos favorites as favorites in Immich (adds only, never removes; the API key needs the asset.update permission).

## v0.72 (2026-12-01)
- The menu bar menu shows when the last backup and the last sync happened, and with photos pending it says why instead of "Backed up" ("waiting for Time Machine", "next automatic backup ~15:06").
- Settings: how often the automatic backup runs — once a day, or every 6, 3 or 1 hours (3 hours by default).
- Exports no longer fail with "The file couldn't be opened" when the backup disk is slow to check a busy file name (e.g. many "FullSizeRender.heic"): the wait is longer and a slow disk is retried. Export errors now say which step failed.

## v0.71 (2026-11-30)
- Files you delete by hand on the backup disk can be sent to a "To Delete" album in Photos from Verify, so you delete them there too. The app never deletes anything itself; it refuses when the disk isn't answering, and points the record at a same-size " (1)" copy instead when one is left.
- The backup-disk trash folder is now "Trash" instead of "Papelera"; an existing Papelera folder is renamed on launch, keeping each item's 30-day timer.

## v0.70 (2026-11-28)
- The window no longer flickers while Replace with JPEG or exports run: the menu bar icon was redrawing the whole window, toolbar included, on every step of every photo.
- RAW-only photos that Photos can't render get a JPEG decoded from the RAW on the backup disk instead (unedited photos only), and when nothing works the error says which step failed.
- The Replace sheet no longer says edits are lost for edited RAW-only photos: their JPEG is rendered with the edits included.

## v0.69 (2026-11-28)
- Replace with JPEG on RAW-only photos saves the new JPEG on the backup disk next to its RAW (safe write, fingerprint checked) before adding it to Photos, so it's backed up right away instead of showing as pending and being downloaded again. If the save fails, nothing changes in Photos.
- A RAW-only photo whose JPEG is already in Photos as a separate photo (same name, same capture time) is skipped instead of getting a second JPEG.

## v0.68 (2026-11-28)
- Replace with JPEG on RAW-only photos keeps the camera data (model, lens, aperture, shutter, ISO, original date, GPS) in the new JPEG, copied from the RAW without re-compressing the image. The first 6 replaced on v0.67 lack it.

## v0.67 (2026-11-28)
- Replace with JPEG also works on RAW-only photos (no JPEG pair): the JPEG is rendered by Photos as it shows the photo, saved at high quality with its camera metadata, after checking the RAW on the backup disk still matches what was exported. The RAW stays on the backup disk; edited RAW-only photos get the same choices as edited RAW + JPEG.

## v0.66 (2026-11-28)
- Hidden photos can be backed up. Photos left them out of the app's lookups unless asked, so they failed with "No longer in Photos" and none had ever been exported. "Open in Photos" on a hidden photo now says it's in the Hidden album.
- "Open Backup Copy" in the right-click menu opens the copy on the backup disk straight in Preview (photos) or QuickTime Player (videos), without the slow Finder reveal on a network share.
- The Status column marks hidden photos ("Pending · Hidden").

## v0.65 (2026-11-28)
- Exports no longer get stuck "Queued" on a network destination. The app used to list the big backup folders (big folders) over SMB looking for leftover `.partial` files before each queue started; on Wi-Fi that took minutes and tied up the share. It now remembers the partials it creates and cleans up only those, in the background at launch.
- "Pending" means the same everywhere: the Pending list, Statistics, the footer and Export All. Photos deleted from Photos before they were backed up are shown on their own line in Statistics instead of as pending.
- The menu bar shows every running activity (export, Replace, sync, quick/full check, compare, copy, move to Trash, Immich), one line each, and its icon changes while something runs.
- Verify / Quick Check can be cancelled.
- "Copy Name" in the right-click menu of the library and the Exports panel.
- The status bar icon detects Wi-Fi vs Ethernet correctly.

## v0.64 (2026-11-28)
- Replace with JPEG leaves shared-album photos alone: they are their own cloud-shared assets, use no iCloud storage, and Photos won't let an app delete them. They show as skipped in the plan (nothing read or imported), and already-replaced ones are left out of the delete with a note.

## v0.63 (2026-11-28)
- Replace with JPEG moves the originals to Recently Deleted in groups of up to 500, one macOS dialog each. Photos refused one very large delete (error 3300). A group that fails is split until the photo blocking it is found; the rest still go, and the message lists what couldn't be deleted. Cancelling a dialog stops and says how many are left.
- The status bar shows how the backup destination is connected: USB disk, NAS over Wi-Fi, or NAS over Ethernet.

## v0.62 (2026-11-28)
- When the backup share is connected over Wi-Fi but a wired connection to the same server is available, the app offers to switch: it pauses the export or Replace, mounts the share again over the faster link, and continues. Setting: "Offer to switch to a faster connection" (on by default). Another share mounted from the same server (such as Time Machine) can keep the old connection; the app then says so.

## v0.61 (2026-11-28)
- Replace with JPEG is faster: it checks the next photos' files on the backup disk while one imports, records replacements in batches, and only copies title/caption/keywords when there are any. Its progress shows the time left.
- Replace can be paused and resumed; Stop (was Cancel) finishes the current photo and moves the replaced originals to Recently Deleted. Quitting during a Replace asks first, and "Stop and Quit" cleans up before closing.

## v0.60 (2026-11-28)
- Statistics (toolbar button and menu bar): iCloud space freed by Replace with JPEG (moved to Recently Deleted, with the date each batch frees by itself, and what's already freed), backup progress by kind and by year, and the backup disk's free space. Read-only.
- The queue resumes by itself when the NAS answers again after a short drop (it used to stay paused), and a network backup disk that got unmounted is mounted again automatically (Keychain password, no prompts). The pause message says so.
- No more freezes when many exported items are selected while the NAS is busy: file paths no longer ask the NAS anything while the window draws.

## v0.59 (2026-11-28)
- The menu bar status counts progress live ("Backing up 1,234 of 5,000") instead of staying at 0, and the menu bar icon is a photo with a download arrow, like the app icon.
- "Python" no longer flashes in the Dock during exports: only Sync and Verify load the macOS app framework.

## v0.58 (2026-11-28)
- Closing the window no longer quits the app: exports keep running from the menu bar. Only Quit (Cmd+Q) quits; clicking the Dock icon reopens the window.
- Name clashes on a NAS fully fixed: after a clash the file tries " (1)", " (2)"… by renaming for real until one is free, because the network share can wrongly report a name as free. A Live Photo's video or a RAW always moves with its photo.

## v0.57 (2026-11-28)
- Fixes exports failing with "an item with the same name already exists": file names now count as taken regardless of upper/lower case (IMG_1.jpg vs IMG_1.JPG on a case-insensitive NAS or disk), and if the final rename still finds the name taken, the file moves to the next free " (n)" name instead of failing. Never overwrites. Live Photo videos and RAWs follow the same name. Use Retry Failed for items that failed this way.

## v0.56 (2026-11-28)
- MCP server (optional, off by default: Settings → Advanced → "Allow the MCP server"). An MCP client on this Mac can ask about the backup (status, pending summary, recent activity and errors, search items) and pause or resume the export queue you started. Pause/resume go through a private local socket only your user can reach; web pages and other users can't. Setup in README.md.

## v0.55 (2026-11-28)
- Exports are much faster: finished files are marked in the database in groups, one write for all of them, instead of one ~1 s write per file. 50 marks went from 31.9 s to 0.6 s.
- Menu bar mode: a menu bar icon shows backup status, with Back Up Now and Open window. Optional launch at login and hiding the Dock icon. Settings → Automatic: automatic daily backup while the Mac is awake, with optional conditions (on AC power, not during Time Machine). Automatic runs export one file at a time and switch to your normal parallel setting when you open the window. The menu bar icon is on by default; automatic backup is off until you turn it on.
- Automatic sync with Photos every N hours, 6 by default (Settings → General → Sync).

## v0.54 (2026-11-27)
- Fixes a crash during exports in v0.53: the Exports panel's job list is a plain scrolling list now, not a macOS table view, which crashed while measuring rows as jobs changed quickly.

## v0.53 (2026-11-27)
- The app no longer freezes when the NAS stalls (e.g. Time Machine backing up to it): no screen checks files on the main thread anymore. Settings → Backup froze the whole app this way. Saved drives' connected state is refreshed in the background.
- The backup disk no longer shows as disconnected, and the queue no longer pauses, when the NAS is just slow to answer; it only counts as disconnected after ~30 s without an answer, or at once if the share is really gone.
- The Exports panel shows "Calculating time left…" until there is enough data for an estimate. Sizes everywhere (header, footer, selection, Size column and sort) count the RAW and Live Photo video too. Clicking the destination ("Backup connected") opens it in Finder.
- The status bar no longer covers the bottom of the Exports panel ("Show Error Log" was hidden).

## v0.52 (2026-11-27)
- Settings is split into tabs (General, Backup, Immich, Advanced) and fits the screen; it was taller than a MacBook display. Files at Once and auto-retry moved to Advanced.
- "Open in Photos" on a replaced RAW+JPEG opens its JPEG replacement; an item no longer in Photos says so instead of doing nothing.

## v0.51 (2026-11-27)
- Selecting many exported items (Cmd+A) no longer freezes the app on a NAS: the "Show in Finder" button and menu decide from the database, and only the click checks the files, off the main thread.
- The app no longer says "SSD" anywhere: buttons, menus, Verify, Compare, Replace with JPEG and the trash say "backup disk" (Spanish "disco de respaldo"), since the destination can be any disk or NAS share.

## v0.50 (2026-11-27)
- Settings → Export → "Files at Once" (1–8, default 3): how many files download and copy at the same time. Also settable with `defaults write com.amauryvela.PhotosTracker maxConcurrentExports -int N`; a change applies when the queue starts its next file.
- Exports panel: "About 1 h 35 min left · 11.6 MB/s", from the files finished in the last 10 minutes; hidden while paused and until there is enough data.
- Exports panel totals and time left count every file of an item (JPEG + RAW + Live Photo video), not just the main file: a queue of RAW+JPEG photos showed only the main files' size.
- A RAW + JPEG photo no longer fails at once when the backup share is slow to answer the folder check: it pauses or retries (up to 3 times) like other share errors.
- The app no longer freezes when the backup share stalls during an export: creating, syncing, hashing, moving and dating the exported files now run off the main thread, with no timeout so a write is never abandoned half done.

## v0.49 (2026-11-27)
- No more freezing with a big export queue: the window no longer redraws or rescans every job on each progress tick or finished file; the Exports panel shows the files in progress, failures, the latest 100 finished and the next 100 queued; marking a file in the database is ~2x faster.
- Exports to a NAS: if the backup disk disconnects, the queue pauses (and resumes by itself when the disk is back) instead of failing every remaining item. Up to 3 files download at once. The app no longer hangs at launch on a disconnected network share. Leftover .partial files are cleaned automatically in every export folder, including RAW+JPEG.

## v0.48 (2026-11-26)
- Change Backup Disk: a file on the new disk counts as already there when it matches the file on the old disk, not the size in the database (which can be stale, or shared by two items after Replace with JPEG). Fixes "67 files … different size" when the copy was fine. The "Checking X of N" count now counts files.
- Settings → Immich: "Sync Albums to Immich" creates each iCloud album in Immich and adds its exported photos (server URL, API key in the Keychain, path where Immich sees the backup). One way, re-runnable, never removes anything; lists what Immich doesn't have yet. Allows plain-HTTP connections on the local network only.

## v0.47 (2026-11-26)
- Settings → Export → "Change Backup Disk…" replaces "Choose…": pick the new disk or folder (e.g. the NAS). The app checks which backed-up files are already there (same place, same size), copies the missing ones verified by SHA-256 (progress, Cancel, Mac stays awake, run again to resume), then points the database, the RAW folder and the saved drives at the new disk in one step. The old disk is never changed. Refuses while anything runs or the Papelera has items; files on neither disk are reported, not blocking. Offers a Quick or Full Check afterwards.

## v0.46 (2026-11-21)
- Settings → Export → "Backup destination": choose where new exports go (e.g. the NAS). Files already exported stay where they are; the Papelera, drive analysis and labels follow the destination.
- Verify skips items on a disk that isn't connected and says so, instead of reporting them all missing.
- Script messages in the status bar follow the app language, and "Opening Photos library…" now reads "Reading the Photos library…".

## v0.45 (2026-11-15)
- Settings → RAW folder → "Rename Folder…": renames the folder on the SSD and every path the app saved for it in one step (e.g. "RAW" → "JPEG + RAW"). Blocked while anything runs.
- The SSD Trash is now "Papelera" at the root of the SSD, and the old copies "Export Again" sets aside go there too (deleted after 30 days or when you empty it). The app no longer uses "Not with the app".

## v0.44 (2026-11-14)
- Drives: "Copy N To…" replaces "Copy Paths": pick a folder (SSD, NAS…) and the files are copied there with their subfolders, each verified by size and SHA-256, never overwriting (identical ones are skipped, others get " (1)"). Checks free space first; progress and Cancel; logged in Activity. The old drive isn't touched.

## v0.43 (2026-11-14)
- Drives: a "Probably" video with a different length or recording time than its same-name match is shown as unique ("Nowhere else", "another video has this name: 0:41 vs 0:12"). All same-name matches are checked.
- Right-click "Probably" rows: Compare (opens both), It's Unique, It's the Same, Undo Decision. "Same" rows with a copy on the SSD can go to the drive's Trash, re-checked just before. Decisions survive Analyze Again while the file is unchanged.
- Right-click: "Show in Finder on <drive>" and "Show Match on the Backup".

## v0.42 (2026-11-14)
- "Drives" in the sidebar: "Analyze a Drive or Folder…" saves each old drive with its name (also when disconnected). Click it to see its files in a table you can filter by result, sort, and Show in Finder. Replaces Verify → "Compare a Folder…".
- "Move N to This Drive's Trash…" for files already identical on the backup SSD: re-checked just before, into that drive's macOS Trash (recoverable). The backup SSD itself can't be analyzed.
- Each analysis and each move is logged in Activity.
- "Probably" now needs the same name, same extension and a size within 10%; an iPhone number shared with another file (IMG_0008.MOV vs IMG_0008.HEIC) shows as "Nowhere else" with a note.

## v0.41 (2026-11-14)
- Verify → "Compare a Folder…": for each photo/video in a folder of an old drive, says if it's already on the backup SSD (identical), only in iCloud, probably the same, or nowhere else. Read-only.

## v0.40 (2026-11-14)
- Fix: Export (right-click, floating button), Resume and Retry Failed wait while a Replace, Sync or Verify runs, so two jobs never write the database at once.

## v0.39 (2026-11-14)
- SSD Trash: items you deleted from Photos can move their SSD files to `Not with the app/Trash/<date>/` (right-click), with Restore. They're deleted for good after 30 days, or now from the "SSD Trash: N" link.
- "Remove N from the List…" for items never exported and no longer in Photos.

## v0.38 (2026-11-14)
- Fix: the window no longer grows taller than the screen after the macOS delete dialog of Replace.

## v0.37 (2026-11-14)
- Hover "SSD connected" to see the volume name and its free space.

## v0.36 (2026-11-14)
- Fix: an exported RAW + JPEG whose RAW (or Live Photo video) isn't on the SSD shows orange "RAW missing on the SSD" instead of "Exported"; Export re-exports it complete. Export on something already complete says so.

## v0.35 (2026-11-14)
- Replace sheet explains why edited photos ask for a choice.

## v0.34 (2026-11-14)
- Replace with JPEG runs in the Exports panel with Cancel and sounds; in-app Activity list; edited photos: skip, replace anyway, or keep with their RAW.

## v0.33 (2026-11-14)
- An imported JPEG that still has its RAW in Photos says "Replace again".

## v0.32 (2026-11-14)
- Activity log, "Replaced with JPEG" status, replaced originals hidden from the normal views; Verify accepts Photos rewriting imported JPEGs.

## v0.31 (2026-11-14)
- Fix: Replace imports the JPEG as data so Photos can't pair it with the RAW again.

## v0.30 (2026-11-14)
- Replace with JPEG (first version).

## v0.29 (2026-11-14)
- Right-click "Delete N from Photos…".

## v0.28 (2026-11-14)
- Toolbar Filter menu.

## v0.27 (2026-11-13)
- Live Photos export their video; Verify reports the same file twice in Photos; RAW + JPEG pairs export the RAW, RAW folder setting, sidebar filter, totals with companions.

## v0.26 (2026-11-13)
- Settings → Language.

## v0.25 (2026-11-13)
- English + Spanish; export queue alerts.

## v0.22–v0.24 (2026-11-09 to 11-13)
- Verify (quick / full), "Export Again" for bad copies, sound + Dock bounce at the end.

Older versions: see `git log` and the tags.
