# PhotoKit scan: parity with the osxphotos scan

Code: `Sources/PhotoKitScan.swift` (PhotoKit calls), `Sources/PhotoKitMapping.swift` (pure mapping, merge and parity report, unit-tested with fakes).
In the Developer ID build it is **not** the default scan: nothing calls it unless the hidden switch below is on, and even then it only writes a text report. The App Store build uses it as its only scan (`PhotoKitSync`), merged with `markMissingDeleted: false`: absence never marks an item deleted there.

## Field by field

Python field (`photos_tracker.py sync`) | PhotoKit source | Parity
---|---|---
`uuid` | `localIdentifier` before the first `/` | Same value for library assets. Cloud-shared assets: check in the report.
`filename` | `originalFilename` of the `.photo` (or `.video`) resource | Same (original name, not the edited one).
`type` | `mediaType == .video` | Same.
`size_bytes` | `PHAssetResource` `fileSize` via KVC | **Undocumented key.** No public API gives a resource's size without downloading it (`requestData`, `requestImageDataAndOrientation` pull the bytes from iCloud). Guarded with `responds(to:)`; if it disappears the size is 0 and the report shows it. **Shared-album items return no main-file size** (their Live Photo video and RAW sizes do come through): size 0 means unknown, so the threshold check keeps the item, the merge keeps the stored size, and a new item shows "—" and skips the export size check. App Review risk is low (KVC on a public class, no private symbol) but not zero.
`date` | `creationDate` | Same instant. The script keeps the photo's own time zone; PhotoKit gives an instant, printed in the Mac's zone, so the calendar day can differ near midnight when the photo was taken elsewhere. Report compares instants (1 s).
`duration_seconds` | `duration` (videos) | Same.
`in_icloud` | none | **Not available.** PhotoKit has no "uploaded to iCloud" flag (`locallyAvailable` is private and means the opposite). The scan leaves the key out, so a merge keeps the DB's old value; new items get none.
`in_library`, `last_seen`, `deleted_at`, `first_seen` | the merge | Same rules as the script (not seen = marked deleted).
`trashed_in_photos` | none | **Not available.** Recently Deleted assets are not fetchable. Seen assets are written `false`; DB items already `true` are skipped by "mark deleted" so they don't look gone. New trash entries are never discovered, and an item moved to the trash looks deleted until the Python sync runs.
`shared_with_you` | none | **Not available.** Messages photos that were never saved have no PHAsset. Written `false` for seen assets; existing `true` items are left alone like the trashed ones.
`albums` | one fetch per `PHAssetCollection` (`.album`, any subtype: regular, shared, imported; folders are flattened) | Titles, same shortcut as the script. Whether the script includes shared-album titles is checked by the report.
`favorite` | `isFavorite` | Same.
`screenshot` | `mediaSubtypes.photoScreenshot` | Same.
`shared` | `sourceType` contains `.typeCloudShared`, fetched with `includeAssetSourceTypes` | Same meaning (the reduced copy). The default fetch omits these, so the scan asks for them explicitly.
`kinds` | `mediaSubtypes` (live, depth effect = portrait, panorama, screen recording, high frame rate = slow-mo, timelapse), `burstIdentifier`, the Selfies smart album, resource UTI | `live_photo`, `portrait`, `selfie`, `screen_recording`, `burst`, `panorama`, `slow_mo`, `time_lapse`, `raw`, `gif`, `raw_jpeg` as in the script. `raw` also fires on the RAW UTI, a superset of the script's filename test. `raw_jpeg` = an `.alternatePhoto` resource exists.
`hidden` | `isHidden`, fetched with `includeHiddenAssets` | Same.
`edited` | an `.adjustmentData` or `.fullSizePhoto` resource | Believed same; report decides.
`named_people` | none | **Not available** (no public people API). Left out: the merge keeps the old value. "Replace with JPEG" uses it to warn about tagged people, so this must be solved before the default scan switches (PhotoKit-free fallback: keep the Python value, or drop the warning).
`raw_size` | `.alternatePhoto` resource `fileSize` | The script reads Photos.sqlite resource type 4; same item, same KVC caveat.
`live_video_size` | `.pairedVideo` resource `fileSize` | Same (type 3).
Items in Shared with You, and `is_raw` threshold rule | n/a | The "RAW always tracked" rule is kept in `passesThreshold`.

Known gaps (minor, not fixed): shared selfies (about 950) lack the `selfie` kind, and portrait videos lack `portrait`.

Intentional difference: the scan sets `includeAllBurstAssets`, so every burst frame is listed, where osxphotos lists only the key or picked frames (about 870 extra items).

Cloud-only originals: their resources still report `fileSize` (Photos knows the size), nothing downloads.

## Performance plan (large libraries)

- One `fetchAssets` with hidden, bursts and cloud-shared included; one `fetchAssets(in:)` per album (not per asset); one smart-album fetch for selfies.
- The only per-asset call is `PHAssetResource.assetResources(for:)` (no batch API), inside an `autoreleasepool`, on a utility-priority task. Expect minutes, not seconds; the report prints the real time.
- If it is too slow: split the index range into chunks and run them with `DispatchQueue.concurrentPerform` (PHFetchResult reads are thread-safe), or scan only assets changed since the last run using `PHPersistentChangeToken` (macOS 13+). Neither is built yet: measure first.

## How to run the parity check (once)

1. Quit nothing: do not run it during an export or a sync. Use the installed or a test build that has this code.
2. `defaults write com.amauryvela.SpareRoll photoKitParity -bool true`, then launch the app. The key resets itself to false at launch, so it runs once.
3. Read `~/Library/Logs/SpareRoll/photokit-parity.txt`: counts by type and kind (DB / scan), ids missing in either direction (Recently Deleted and Shared with You are listed as expected), field mismatches with examples (size, albums, kinds, date, flags), a dry-run of the merge (new / updated / would-be-deleted), and the scan time.
4. If Photos access was never granted the report says so. The scan never asks for it.

The run reads the production DB and Photos, and writes only the report. It does not call the merge on disk.

## Needed before the scan can become the default

Sizes via KVC verified on real data (report: `size_bytes` mismatches near 0), a plan for `in_icloud`, `trashed_in_photos`, `shared_with_you`, `named_people`, and the Python `sync` threshold flow (`minVideoMB`/`minPhotoMB`) wired to `mergeScan`.
