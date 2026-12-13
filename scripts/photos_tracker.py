#!/usr/bin/env python3
"""
photos_tracker.py — persistent tracker for heavy Photos library items.

Keeps a running database (heavy_photos_db.json) of large photos/videos so
that items remain visible even after being deleted from the
Photos library (e.g. once exported and removed to free up space).

Run with the osxphotos pipx venv python:
    scripts/photos.sh sync   (or any python3 that can import osxphotos)
    ... photos_tracker.py mark-exported <uuid> [--path /Volumes/SSD/file.mov]
"""

import argparse
import datetime
import json
import os
import re
import sys

DEFAULT_EXPORT_DEST = "/Volumes/Backup"

# Production DB. Only the installed app (and you, by hand) should ever use it.
PROD_DB_PATH = os.path.expanduser("~/Library/Application Support/SpareRoll/heavy_photos_db.json")
# Tests point PHOTOS_TRACKER_DB at a throwaway DB so they never touch production.
DB_PATH = os.environ.get("PHOTOS_TRACKER_DB") or PROD_DB_PATH
# After every production save, only when the app's "Back up the list to iCloud Drive" setting is on (it passes PHOTOS_TRACKER_ICLOUD_BACKUP=1):
# latest copy + one per day (last 14) in iCloud Drive, in case the Mac's copy is lost or damaged.
ICLOUD_BACKUP_DIR = os.path.expanduser("~/Library/Mobile Documents/com~apple~CloudDocs/Spare Roll")
ICLOUD_KEEP_DAILY = 14
ICLOUD_MIN_INTERVAL_S = 600  # at most one copy per 10 min: with the whole library the DB is large and exports save it constantly
VERIFY_LOG_DIR = os.environ.get("PHOTOS_TRACKER_LOG_DIR") or os.path.expanduser("~/Library/Logs/SpareRoll")  # tests use a temp folder
MEDIA_EXTENSIONS = {"jpg", "jpeg", "heic", "heif", "png", "gif", "tif", "tiff", "webp", "raf", "arw", "dng", "cr2", "cr3", "nef", "orf", "rw2",
                    "mov", "mp4", "m4v", "avi", "3gp", "mts", "mpg"}
RAW_EXTENSIONS = {"raf", "arw", "cr2", "cr3", "nef", "dng", "orf", "rw2", "raw", "srw", "pef"}


def file_ext(filename):
    return os.path.splitext(filename or "")[1].lstrip(".").upper() or "?"


def is_raw(filename):
    return os.path.splitext(filename or "")[1].lstrip(".").lower() in RAW_EXTENSIONS


VIDEO_THRESHOLD_BYTES = 200 * 1024 * 1024  # track videos >= 200MB
PHOTO_THRESHOLD_BYTES = 10 * 1024 * 1024   # track photos >= 10MB


def human_size(num_bytes):
    size = float(num_bytes)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if size < 1024:
            return f"{size:.1f}{unit}"
        size /= 1024
    return f"{size:.1f}PB"


def human_duration(seconds):
    if not seconds:
        return ""
    seconds = int(round(seconds))
    h, rem = divmod(seconds, 3600)
    m, s = divmod(rem, 60)
    if h:
        return f"{h}:{m:02d}:{s:02d}"
    return f"{m}:{s:02d}"


def load_db():
    if os.path.exists(DB_PATH):
        with open(DB_PATH) as f:
            return json.load(f)
    return {}


def save_db(db):
    # Write to a temp file and swap it in, so a crash or a concurrent reader never sees a half-written DB.
    os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
    tmp = DB_PATH + ".tmp"
    with open(tmp, "w") as f:
        # dumps + one write, same bytes: json.dump(f) streams through the pure-Python encoder, 1.2 s vs 0.3 s for the 75 MB DB.
        f.write(json.dumps(db, indent=2, sort_keys=True))
        f.flush()
        os.fsync(f.fileno())  # data on disk before the swap, like the Swift writer
    os.replace(tmp, DB_PATH)
    if os.path.abspath(DB_PATH) == PROD_DB_PATH:
        backup_to_icloud()


def backup_to_icloud(force=False):
    import glob, shutil, time
    if os.environ.get("PHOTOS_TRACKER_ICLOUD_BACKUP") != "1":
        return
    try:
        os.makedirs(ICLOUD_BACKUP_DIR, exist_ok=True)
        latest = os.path.join(ICLOUD_BACKUP_DIR, "heavy_photos_db.json")
        if not force and os.path.exists(latest) and time.time() - os.path.getmtime(latest) < ICLOUD_MIN_INTERVAL_S:
            return
        shutil.copy2(DB_PATH, os.path.join(ICLOUD_BACKUP_DIR, "heavy_photos_db.json"))
        daily = os.path.join(ICLOUD_BACKUP_DIR, f"heavy_photos_db-{datetime.date.today().isoformat()}.json")
        shutil.copy2(DB_PATH, daily)  # overwritten during the day, so it holds that day's last state
        for old in sorted(glob.glob(os.path.join(ICLOUD_BACKUP_DIR, "heavy_photos_db-*.json")))[:-ICLOUD_KEEP_DAILY]:
            os.remove(old)
    except OSError as e:
        # The local save already succeeded; a failed backup must not fail the export.
        print(f"WARNING: iCloud backup failed: {e}", file=sys.stderr)


# Photos' "Media Types" that osxphotos can read. Spatial, Cinematic, Dual Capture and Long Exposure aren't exposed (osxphotos 0.76);
# Documents/Receipts/etc. come from Photos' search index, which osxphotos can't find on this macOS.
MEDIA_KINDS = ["live_photo", "portrait", "selfie", "screen_recording", "burst", "panorama", "slow_mo", "time_lapse"]


def media_kinds(p):
    kinds = [k for k in MEDIA_KINDS if getattr(p, k, False)]
    if is_raw(p.original_filename) or p.israw:
        kinds.append("raw")
    if (p.uti_original or "") == "com.compuserve.gif":
        kinds.append("gif")
    if p.has_raw:  # RAW+JPEG pair: the RAW is a second original behind the JPEG
        kinds.append("raw_jpeg")
    return kinds


def companion_sizes(db_path):
    """uuid -> {"raw_size", "live_video_size"}: the originals Photos keeps behind an item's main file (a RAW+JPEG pair's RAW,
    a Live Photo's video). osxphotos doesn't expose their sizes; Photos.sqlite has them. Read-only."""
    import sqlite3
    con = sqlite3.connect(f"file:{db_path}?mode=ro&immutable=1", uri=True)
    try:
        rows = con.execute("""select a.ZUUID, r.ZRESOURCETYPE, r.ZDATALENGTH from ZINTERNALRESOURCE r join ZASSET a on r.ZASSET = a.Z_PK
                              where r.ZVERSION = 0 and r.ZRECIPEID = 0 and r.ZRESOURCETYPE in (3, 4)""").fetchall()
    finally:
        con.close()
    sizes = {}
    for uuid, kind, length in rows:  # resource type 3 = Live Photo video, 4 = alternate original (the RAW of RAW+JPEG)
        sizes.setdefault(uuid, {})["live_video_size" if kind == 3 else "raw_size"] = length
    return sizes


def open_photos_db():
    """Always the system Photos library, the one exports use. A bare PhotosDB() opens whichever library Photos had open last,
    and a scan of another library would mark every tracked item as deleted."""
    import osxphotos
    from osxphotos.utils import get_last_library_path, get_system_library_path

    path = get_system_library_path()
    if not path:
        # osxphotos can't tell on some macOS versions: trust the last-opened library only if it is the default one.
        default = os.path.expanduser("~/Pictures/Photos Library.photoslibrary")
        last = get_last_library_path()
        if not last or os.path.realpath(str(last)) != os.path.realpath(default):
            sys.exit("Could not find the system Photos library. Open your system library in Photos (hold Option while launching "
                     "Photos, pick it, then Photos > Settings > General > Use as System Photo Library) and scan again.")
        path = default
    return osxphotos.PhotosDB(dbfile=path)


def sync(video_threshold=VIDEO_THRESHOLD_BYTES, photo_threshold=PHOTO_THRESHOLD_BYTES):
    say("reading")
    photosdb = open_photos_db()
    all_photos = photosdb.photos()
    # Recently Deleted items are still recoverable: track them (flagged) instead of letting them look deleted or pending.
    trashed_uuids = set()
    for t in photosdb.photos(intrash=True):
        trashed_uuids.add(t.uuid)
        all_photos.append(t)
    print(f"Loaded {len(all_photos)} items from library.", file=sys.stderr)
    try:
        extra_sizes = companion_sizes(photosdb.db_path)
    except Exception as err:  # schema changes between macOS versions: sizes are nice to have, the sync must not fail
        say("sizes_failed", err=err)
        extra_sizes = {}

    db = load_db()
    now = datetime.datetime.now().isoformat(timespec="seconds")
    seen_uuids_in_library = {p.uuid for p in all_photos}

    added, updated = 0, 0
    for p in all_photos:
        size = p.original_filesize or 0
        if p.ismovie:
            threshold = video_threshold
        elif is_raw(p.original_filename):
            threshold = 0  # track all RAW files regardless of size
        else:
            threshold = photo_threshold
        if size < threshold:
            continue

        duration = None
        if p.ismovie and p.exif_info:
            duration = p.exif_info.duration

        entry = db.get(p.uuid, {})
        is_new = p.uuid not in db
        entry.update({
            "uuid": p.uuid,
            "filename": p.original_filename,
            "size_bytes": size,
            "type": "video" if p.ismovie else "photo",
            "date": p.date.isoformat() if p.date else None,
            "in_icloud": bool(p.incloud),
            "duration_seconds": duration,
            "in_library": True,
            "last_seen": now,
            # A photo in Recently Deleted can be recovered; a Messages photo never saved to the library has no PhotoKit asset.
            "trashed_in_photos": p.uuid in trashed_uuids,
            "shared_with_you": bool(p.syndicated and not p.saved_to_library),
            # Photos' own grouping, so the app can show a sidebar and later find "every file of album X" (path is exported_path).
            # Limit: albums by title, not UUID; two albums with the same name in different folders merge in the sidebar.
            "albums": sorted(set(p.albums)),
            "favorite": bool(p.favorite),
            "screenshot": bool(p.screenshot),
            "shared": bool(p.shared),  # in a shared album: a 720p/reduced copy, not one of the user's originals
            "kinds": media_kinds(p),
            "hidden": bool(p.hidden),
            "edited": bool(p.hasadjustments),  # edits live only in Photos: "Replace with JPEG" skips these
            "named_people": len([n for n in p.persons if n and n != "_UNKNOWN_PERSON_"]),
        })
        for key in ("raw_size", "live_video_size"):
            if key in extra_sizes.get(p.uuid, {}):
                entry[key] = extra_sizes[p.uuid][key]
            else:
                entry.pop(key, None)
        entry.setdefault("first_seen", now)
        entry.setdefault("exported", False)
        entry.setdefault("exported_at", None)
        entry.setdefault("exported_path", None)
        entry.pop("deleted_at", None)
        db[p.uuid] = entry
        added += 1 if is_new else 0
        updated += 1 if not is_new else 0

    # mark anything previously tracked but no longer in the library at all
    newly_deleted = 0
    for uuid, entry in db.items():
        if uuid not in seen_uuids_in_library and entry.get("in_library", True):
            entry["in_library"] = False
            entry["deleted_at"] = now
            newly_deleted += 1

    save_db(db)
    if os.path.abspath(DB_PATH) == PROD_DB_PATH:
        backup_to_icloud(force=True)
    print(f"Sync complete: {added} new, {updated} updated, {newly_deleted} newly marked deleted.", file=sys.stderr)
    say("db_tracks", n=len(db), path=DB_PATH)


def apply_mark(db, uuid, path=None, sha256=None, video_path=None, video_sha256=None, raw_path=None, raw_sha256=None):
    """Mark one item exported in the in-memory `db`. Returns the filename; KeyError if the uuid is unknown."""
    if uuid not in db:
        raise KeyError(f"UUID {uuid} not found in tracker database. Run 'sync' first.")
    db[uuid]["exported"] = True
    db[uuid]["exported_at"] = datetime.datetime.now().isoformat(timespec="seconds")
    if path:
        db[uuid]["exported_path"] = path
    if sha256:
        db[uuid]["sha256"] = sha256  # fingerprint of the exported file, for a later "Verify"
    if video_path:  # a Live Photo's paired video, exported next to the photo
        db[uuid]["live_video_path"] = video_path
        db[uuid]["live_video_sha256"] = video_sha256
    if raw_path:  # a RAW+JPEG pair's RAW, exported next to the JPEG
        db[uuid]["raw_path"] = raw_path
        db[uuid]["raw_sha256"] = raw_sha256
    return db[uuid]["filename"]


def mark_exported(uuid, path=None, sha256=None, video_path=None, video_sha256=None, raw_path=None, raw_sha256=None):
    db = load_db()
    try:
        name = apply_mark(db, uuid, path, sha256, video_path, video_sha256, raw_path, raw_sha256)
    except KeyError as e:
        sys.exit(e.args[0])
    save_db(db)
    say("marked", name=name, uuid=uuid)


def mark_exported_batch(json_path):
    """Mark many items with one load and one save (the app coalesces finished exports). `json_path` holds a list of
    {uuid, path, sha256, video_path, video_sha256, raw_path, raw_sha256}. An unknown uuid prints `FAIL<TAB>uuid<TAB>why`
    and fails only itself; every other uuid is marked. A failed save raises, so the exit code is non-zero for all."""
    with open(json_path) as f:
        entries = json.load(f)
    db = load_db()
    ok = 0
    for e in entries:
        try:
            apply_mark(db, e["uuid"], *(e.get(k) for k in ("path", "sha256", "video_path", "video_sha256", "raw_path", "raw_sha256")))
            ok += 1
        except KeyError as err:
            print(f"FAIL\t{e['uuid']}\t{err.args[0]}", file=sys.stderr)
    if ok:
        save_db(db)
    print(f"Marked {ok} of {len(entries)}", file=sys.stderr)


def apply_replaced(db, old, new, path, sha256, size=None):
    """Record in the in-memory `db` that RAW+JPEG `old` was replaced by the JPEG-only import `new`. Returns the filename;
    KeyError if `old` is unknown. Nothing is changed when it raises.
    RAW-only `old`: its exported file becomes its `raw_*` (so it reads like a replaced pair that keeps only its RAW). With a
    `path` the rendered JPEG was saved there and `new` counts as exported; with no `path` it isn't on the disk and `new` is a
    pending JPEG-only item of `size` bytes."""
    if old not in db:
        raise KeyError(f"UUID {old} not found in tracker database.")
    o = db[old]
    kinds = o.get("kinds") or []
    raw_only = "raw" in kinds and "raw_jpeg" not in kinds
    pending = path is None
    if (raw_only or pending) and not (o.get("exported_path") and o.get("sha256") and (size or not pending)):
        raise KeyError(f"UUID {old} has no backed-up RAW to replace.")
    size = size if pending else os.path.getsize(path)
    if o.get("replaces"):  # redoing an earlier JPEG-only import that Photos re-paired with the RAW: link to the true original
        root = o["replaces"]
        del db[old]
    else:
        root = old
    now = datetime.datetime.now().isoformat(timespec="seconds")
    n = {k: v for k, v in o.items() if not k.startswith(("raw_", "live_video_")) and k not in ("deleted_at", "replaced_by")}
    n.update(uuid=new, size_bytes=size, exported_size=size, exported=True, exported_path=path, sha256=sha256, exported_at=now,
             in_library=True, first_seen=now, last_seen=now, edited=False, replaces=root,
             kinds=[k for k in o.get("kinds") or [] if k not in ("raw_jpeg", "raw")])
    if pending:
        for k in ("exported_size", "exported_path", "sha256", "exported_at"):
            n.pop(k, None)
        n["exported"] = False
    if raw_only:
        n["filename"] = os.path.splitext(o["filename"])[0] + ".JPG"
        o.update(raw_path=o.pop("exported_path"), raw_sha256=o.pop("sha256"), raw_size=o["size_bytes"])
    db[new] = n
    db[root]["replaced_by"] = new
    return o["filename"]


def mark_replaced(old, new, path, sha256):
    """"Replace with JPEG": the app imported the exported JPEG of RAW+JPEG `old` into Photos as the new item `new`.
    The new item owns the JPEG and counts as exported (same file, never copied again); the old one keeps only the RAW."""
    db = load_db()
    try:
        name = apply_replaced(db, old, new, path, sha256)
    except KeyError as e:
        sys.exit(e.args[0])
    save_db(db)
    say("replaced", name=name, old=old, new=new)


def mark_replaced_batch(json_path):
    """Like mark-replaced for many items with one load and one save. `json_path` holds a list of {uuid (the original), new, path,
    sha256}. A bad entry prints `FAIL<TAB>uuid<TAB>why` and fails only itself. A failed save raises: non-zero for all."""
    with open(json_path) as f:
        entries = json.load(f)
    db = load_db()
    ok = 0
    for e in entries:
        try:
            apply_replaced(db, e["uuid"], e["new"], e.get("path"), e.get("sha256"), int(e.get("size") or 0))
            ok += 1
        except (KeyError, OSError) as err:
            print(f"FAIL\t{e['uuid']}\t{err.args[0] if isinstance(err, KeyError) else err}", file=sys.stderr)
    if ok:
        save_db(db)
    print(f"Replaced {ok} of {len(entries)}", file=sys.stderr)


def keep_raw(uuids):
    """The user chose to keep these RAW+JPEG pairs as they are in Photos (e.g. edited there): Replace with JPEG stops offering them."""
    db = load_db()
    for uuid in uuids:
        if uuid not in db:
            sys.exit(f"UUID {uuid} not found in tracker database.")
        db[uuid]["keep_raw"] = True
    save_db(db)
    say("kept", n=len(uuids))


def unmark_exported(uuids, set_aside=None):
    """Back to "not exported", e.g. a copy that isn't byte-identical. Its file is moved to `set_aside` (never deleted),
    so a new export gets the original name."""
    db = load_db()
    for uuid in uuids:
        if uuid not in db:
            sys.exit(f"UUID {uuid} not found in tracker database.")
    if set_aside:
        check_can_move([p for u in uuids for p in item_files(db[u])], set_aside)
    done, failure = 0, None
    for uuid in uuids:
        e = db[uuid]
        if set_aside:
            moved, failure = move_aside(item_files(e), set_aside, "set_aside")
            if failure and not moved:
                break
        e.update(exported=False, exported_at=None, exported_path=None)
        e.pop("to_delete", None), e.pop("to_delete_at", None)
        for k in ("sha256", "live_video_path", "live_video_sha256", "raw_path", "raw_sha256"):
            e.pop(k, None)
        done += 1
        if failure:  # a file that couldn't be put back is in the set-aside folder: the item counts as moved
            break
    if done:
        save_db(db)  # always record what moved, even when a later item failed
    exit_if_failed(failure, done, len(uuids))
    say("unmarked", n=len(uuids))


TO_DELETE_ALBUM = "To Delete"  # must equal toDeleteAlbumTitle in Sources/ToDelete.swift


def mark_to_delete(json_path):
    """The app put these items in the Photos album "To Delete" (the user deleted their backup file on purpose). `json_path` holds a
    list of {uuid} to flag, or {uuid, path} for an item whose file is still on the disk under another name: that item just
    points at it. Nothing is deleted anywhere; the flag only keeps Verify from offering to export them again."""
    with open(json_path) as f:
        entries = json.load(f)
    db = load_db()
    now = datetime.datetime.now().isoformat(timespec="seconds")
    for en in entries:
        if en["uuid"] not in db:
            sys.exit(f"UUID {en['uuid']} not found in tracker database.")
    for en in entries:
        e = db[en["uuid"]]
        if en.get("path"):
            e["exported_path"] = en["path"]
        else:
            e.update(to_delete=True, to_delete_at=now)
    save_db(db)
    print(f"Flagged {sum(1 for en in entries if not en.get('path'))}, re-pointed {sum(1 for en in entries if en.get('path'))}", file=sys.stderr)


def free_path(folder, name):
    """`folder/name`, or `name (1)`, `(2)`... if taken: files are moved there, never overwritten."""
    os.makedirs(folder, exist_ok=True)
    base, ext = os.path.splitext(name)
    dest, n = os.path.join(folder, name), 1
    while os.path.exists(dest):
        dest, n = os.path.join(folder, f"{base} ({n}){ext}"), n + 1
    return dest


def check_can_move(paths, folder):
    """Refuse before moving anything when a rename into `folder` would fail halfway: another disk (a rename can't cross
    disks) or a folder we can't write to."""
    os.makedirs(folder, exist_ok=True)
    dev = os.stat(folder).st_dev
    for p in paths:
        if os.path.exists(p) and os.stat(p).st_dev != dev:
            sys.exit(f"{p} is on a different disk than {folder}: nothing was moved.")
    if not os.access(folder, os.W_OK | os.X_OK):
        sys.exit(f"{folder} is not writable: nothing was moved.")


def move_aside(paths, folder, key):
    """Move the existing `paths` into `folder` (never overwriting). If one fails, the ones already moved go back. Returns
    (moved, err): `moved` is [[old, new], ...] for what really sits in `folder` now (a put-back that also failed stays
    here, so the DB and purge-trash agree with the disk), `err` the first OSError or None."""
    moved, err = [], None
    try:
        for path in paths:
            if os.path.exists(path):
                dest = free_path(folder, os.path.basename(path))
                os.rename(path, dest)
                moved.append([path, dest])
    except OSError as e:
        err, stuck = e, []
        for old, new in reversed(moved):
            try:
                os.rename(new, old)
            except OSError:
                stuck.append([old, new])
        moved = stuck[::-1]
    for old, new in moved:
        say(key, path=old, dest=new)
    return moved, err


def exit_if_failed(err, done, total):
    if err:
        sys.exit(f"Stopped at {err.filename}: {err.strerror}. {done} of {total} items were moved and recorded.")


def item_files(e):
    return [p for p in (e.get("exported_path"), e.get("live_video_path"), e.get("raw_path")) if p]


def trash_ssd(uuids, trash_dir):
    """The user deleted these from Photos on purpose: move their files on the SSD into trash_dir/<today>/. Restorable with
    restore-ssd; purge-trash deletes them for good later. A replaced RAW is the backup the user kept on purpose: never trashed."""
    db = load_db()
    for uuid in uuids:
        e = db.get(uuid)
        if not e or not e.get("exported") or e.get("in_library") is not False or e.get("replaced_by") or e.get("trashed_at"):
            sys.exit(f"{uuid}: only exported items that are no longer in Photos can go to the backup disk trash.")
        if not any(os.path.exists(p) for p in item_files(e)):  # SSD unplugged, or files already gone: nothing to track
            sys.exit(f"{e['filename']}: none of its files are on the backup disk.")
    now = datetime.datetime.now()
    day = os.path.join(trash_dir, f"{now:%Y-%m-%d}")
    check_can_move([p for u in uuids for p in item_files(db[u])], day)
    done, failure = 0, None
    for uuid in uuids:
        e = db[uuid]
        moved, failure = move_aside(item_files(e), day, "trashed")
        if failure and not moved:
            break
        e["trashed_at"], e["trash_files"] = now.isoformat(timespec="seconds"), moved
        done += 1
        if failure:  # a file that couldn't be put back is in the trash: it is recorded, restore-ssd can bring it back
            break
    if done:
        save_db(db)  # always record what moved, even when a later item failed
    exit_if_failed(failure, done, len(uuids))
    say("moved_trash", n=len(uuids))


def restore_ssd(uuids):
    """Undo trash-ssd: files go back where they were. Refuses if something already sits there."""
    db = load_db()
    for uuid in uuids:
        e = db.get(uuid)
        if not e or not e.get("trashed_at"):
            sys.exit(f"{uuid}: not in the backup disk trash.")
        for orig, dest in e.get("trash_files") or []:
            if os.path.exists(orig):
                sys.exit(f"{orig} already exists: not overwriting it.")
            if not os.path.exists(dest):
                sys.exit(f"{dest} is missing from the trash (is the backup disk connected?).")
    for uuid in uuids:
        e = db[uuid]
        for orig, dest in e.get("trash_files") or []:
            os.rename(dest, orig)
            say("restored", path=orig)
        e.pop("trashed_at"), e.pop("trash_files", None)
    save_db(db)
    say("restored_n", n=len(uuids))


def purge_trash(trash_dir, days):
    """Delete for good what has been in the SSD trash for `days` or more (0 = everything), and drop those items from the DB:
    they're gone from Photos and from the SSD. Only files inside trash_dir are deleted. An item that came back to Photos
    (restored from Recently Deleted) is skipped: it waits for restore-ssd."""
    if not os.path.isdir(trash_dir):
        sys.exit(f"{trash_dir} not found (is the backup disk connected?).")
    root = os.path.realpath(trash_dir) + os.sep
    cutoff = datetime.datetime.now() - datetime.timedelta(days=days)
    db = load_db()
    gone = 0
    for uuid, e in list(db.items()):
        t = e.get("trashed_at")
        if not t or e.get("in_library") is not False or datetime.datetime.fromisoformat(t) > cutoff:
            continue
        files = [dest for _, dest in e.get("trash_files") or []]
        if any(not os.path.realpath(f).startswith(root) for f in files):
            say("skipped_outside", name=e['filename'], trash=trash_dir)
            continue
        for f in files:
            if os.path.exists(f):
                os.remove(f)
            try:
                os.rmdir(os.path.dirname(f))  # the day folder, once empty
            except OSError:
                pass
        say("deleted", name=e['filename'])
        del db[uuid]
        gone += 1
    save_db(db)
    # Copies set aside by a re-export have no DB record: they sit in dated day folders and go by folder date.
    # Files still listed in a trashed item's trash_files (kept, or waiting for restore-ssd) are left alone.
    keep = {os.path.realpath(dest) for e in db.values() for _, dest in e.get("trash_files") or []}
    last_day = f"{cutoff:%Y-%m-%d}"
    for day in sorted(os.listdir(trash_dir)):
        folder = os.path.join(trash_dir, day)
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", day) or day > last_day or os.path.islink(folder) or not os.path.isdir(folder):
            continue
        for name in os.listdir(folder):
            f = os.path.join(folder, name)
            if os.path.isfile(f) and not os.path.islink(f) and os.path.realpath(f) not in keep:
                os.remove(f)
        try:
            os.rmdir(folder)
        except OSError:
            pass
    say("emptied", n=gone)


def forget(uuids):
    """Drop items that were never exported and are no longer in Photos: nothing of them is left anywhere."""
    db = load_db()
    for uuid in uuids:
        e = db.get(uuid)
        if not e or e.get("exported") or e.get("in_library") is not False:
            sys.exit(f"{uuid}: only items never exported and no longer in Photos can be removed from the list.")
    for uuid in uuids:
        del db[uuid]
    save_db(db)
    say("removed", n=len(uuids))


def rewrite_prefix(db, old, new):
    """The DB with every string under folder `old` moved under `new` ("old2/x" is not inside "old"), and how many changed."""
    count = 0

    def fix(v):
        nonlocal count
        if isinstance(v, str) and (v == old or v.startswith(old + "/")):
            count += 1
            return new + v[len(old):]
        if isinstance(v, list):
            return [fix(x) for x in v]
        if isinstance(v, dict):
            return {k: fix(x) for k, x in v.items()}
        return v

    return {uuid: fix(e) for uuid, e in db.items()}, count


def relink(old, new):
    """Point every DB path under the old backup root at the new one. Renames nothing on disk: the app copied the files first."""
    old, new = old.rstrip("/"), new.rstrip("/")
    if old == new or new.startswith(old + "/") or old.startswith(new + "/"):
        sys.exit("One folder can't be inside the other.")
    new_db, count = rewrite_prefix(load_db(), old, new)
    save_db(new_db)
    say("relinked", n=count)


def move_folder(old, new):
    """Rename a folder and rewrite every DB path inside it, so nothing ends up pointing at the old name."""
    old, new = old.rstrip("/"), new.rstrip("/")
    parent = os.path.dirname(new)
    if not os.path.isdir(old):
        sys.exit(f"{old} is not a folder.")
    if os.path.lexists(new):
        sys.exit(f"{new} already exists.")
    if not os.path.isdir(parent):
        sys.exit(f"{parent} doesn't exist.")
    if os.stat(old).st_dev != os.stat(parent).st_dev:
        sys.exit("The new name must be on the same disk.")
    if new.startswith(old + "/") or old.startswith(new + "/"):
        sys.exit("One folder can't be inside the other.")
    new_db, count = rewrite_prefix(load_db(), old, new)
    os.rename(old, new)
    try:
        save_db(new_db)
    except Exception as err:
        os.rename(new, old)
        sys.exit(f"Couldn't save the database, folder put back: {err}")
    say("renamed", old=os.path.basename(old), new=os.path.basename(new), n=count)


# Status lines the app shows, in its UI language (--lang). Lines the app parses (Loaded, Sync/Verify/Compare complete,
# Checked, Compared) stay plain English: the app words them itself.
MSG = {
    "en": {
        "reading": "Reading the Photos library…",
        "sizes_failed": "Couldn't read RAW/Live Photo sizes: {err}",
        "db_tracks": "Database now tracks {n} items -> {path}",
        "marked": "Marked {name} ({uuid}) as exported.",
        "replaced": "Replaced {name} ({old}) with JPEG-only item {new}.",
        "kept": "Kept {n} as RAW + JPEG.",
        "set_aside": "Set aside {path} -> {dest}",
        "unmarked": "Unmarked {n} items.",
        "trashed": "Trashed {path} -> {dest}",
        "moved_trash": "Moved {n} items to the backup disk trash.",
        "restored": "Restored {path}",
        "restored_n": "Restored {n} items.",
        "skipped_outside": "Skipped {name}: a file is outside {trash}",
        "deleted": "Deleted {name}",
        "emptied": "Emptied {n} items from the backup disk trash.",
        "removed": "Removed {n} items from the list.",
        "renamed": "Renamed {old} to {new}: {n} paths updated.",
        "relinked": "Backup disk changed: {n} paths updated.",
    },
    "es": {
        "reading": "Leyendo la biblioteca de Fotos…",
        "sizes_failed": "No se pudieron leer los tamaños de RAW/Live Photo: {err}",
        "db_tracks": "La base de datos ahora sigue {n} elementos -> {path}",
        "marked": "{name} ({uuid}) marcado como exportado.",
        "replaced": "{name} ({old}) reemplazado por el elemento solo JPEG {new}.",
        "kept": "{n} conservados como RAW + JPEG.",
        "set_aside": "Apartado {path} -> {dest}",
        "unmarked": "{n} elementos desmarcados.",
        "trashed": "Enviado a la papelera {path} -> {dest}",
        "moved_trash": "{n} elementos movidos a la papelera del disco de respaldo.",
        "restored": "Restaurado {path}",
        "restored_n": "{n} elementos restaurados.",
        "skipped_outside": "Omitido {name}: un archivo está fuera de {trash}",
        "deleted": "Eliminado {name}",
        "emptied": "{n} elementos eliminados de la papelera del disco de respaldo.",
        "removed": "{n} elementos quitados de la lista.",
        "renamed": "{old} renombrado a {new}: {n} rutas actualizadas.",
        "relinked": "Disco de respaldo cambiado: {n} rutas actualizadas.",
    },
}
UI_LANG = "en"


def say(key, **kw):
    print(MSG.get(UI_LANG, MSG["en"])[key].format(**kw), file=sys.stderr)


# Problem details shown in the app, in its UI language (--lang). Kinds stay English codes: the app groups and explains them.
VERIFY_TEXT = {
    "en": {
        "on_ssd": "identical to {name} on the backup disk",
        "in_icloud": "{name} is in Photos but not on the backup disk yet",
        "probably_photos": "same name as {name} in Photos, {a} vs {b}",
        "probably_ssd": "same name as {name} on the backup disk, {a} vs {b}",
        "probably_content": "same name and size as {name} on the backup disk, but the content doesn't match or couldn't be compared",
        "same_duration": ", {d} both",
        "other_video_length": "another video has this name: {a} vs {b}",
        "other_video_date": "another video has this name: recorded {a} vs {b}",
        "nowhere": "no file with this name or content in Photos or on the backup disk",
        "nowhere_name": "another file has this name in Photos",
        "unreadable": "couldn't read it: {err}",
        "duplicate": "{n} Photos items point to the same file",
        "not_connected": "{n} items are on {name}, which isn't connected: not checked.",
        "missing_file": "marked as exported but not on the backup disk",
        "to_delete": "in the \"{album}\" album in Photos",
        "size_db": "{disk} bytes on the backup disk, {db} in the database",
        "size_photos": "{disk} bytes on the backup disk, {photos} in Photos",
        "name": "in Photos it's called {name}",
        "date": "the file says {file}, Photos says {photos}",
        "no_hash": "no SHA-256 stored to compare with",
        "unreadable": "couldn't read it: {err}",
        "hash": "the content changed since it was exported (different SHA-256)",
        "pending": "waiting to be exported",
        "not_in_db": "not in the database (run Sync)",
        "no_date": "no date",
        "orphan": "on the backup disk but no item in the database points to it",
        "missing_live_video": "Live Photo exported without its video",
        "missing_raw": "RAW+JPEG exported without its RAW",
        "size_companion": "{disk} bytes on the backup disk, {photos} in Photos",
        "same_content": "identical to {other} (the same file is in Photos twice)",
        "companion_name": "should be called {name}, like its main file",
    },
    "es": {
        "on_ssd": "idéntico a {name} en el disco de respaldo",
        "in_icloud": "{name} está en Fotos pero todavía no en el disco de respaldo",
        "probably_photos": "mismo nombre que {name} en Fotos, {a} vs {b}",
        "probably_ssd": "mismo nombre que {name} en el disco de respaldo, {a} vs {b}",
        "probably_content": "mismo nombre y tamaño que {name} en el disco de respaldo, pero el contenido no coincide o no se pudo comparar",
        "same_duration": ", {d} ambos",
        "other_video_length": "otro video tiene este nombre: {a} vs {b}",
        "other_video_date": "otro video tiene este nombre: grabado {a} vs {b}",
        "nowhere": "no hay ningún archivo con este nombre o contenido en Fotos ni en el disco de respaldo",
        "nowhere_name": "otro archivo tiene este nombre en Fotos",
        "unreadable": "no se pudo leer: {err}",
        "duplicate": "{n} elementos de Fotos apuntan al mismo archivo",
        "not_connected": "{n} elementos están en {name}, que no está conectado: no se han comprobado.",
        "missing_file": "marcado como exportado pero no está en el disco de respaldo",
        "to_delete": "en el álbum \"{album}\" de Fotos",
        "size_db": "{disk} bytes en el disco de respaldo, {db} en la base",
        "size_photos": "{disk} bytes en el disco de respaldo, {photos} en Fotos",
        "name": "en Fotos se llama {name}",
        "date": "el archivo dice {file}, Fotos dice {photos}",
        "no_hash": "no hay SHA-256 guardado para comparar",
        "unreadable": "no se pudo leer: {err}",
        "hash": "el contenido cambió desde que se exportó (SHA-256 distinto)",
        "pending": "pendiente de exportar",
        "not_in_db": "no está en la base (haz Sync)",
        "no_date": "sin fecha",
        "orphan": "está en el disco de respaldo pero ningún elemento de la base apunta a él",
        "missing_live_video": "Live Photo exportada sin su video",
        "missing_raw": "RAW+JPEG exportada sin su RAW",
        "size_companion": "{disk} bytes en el disco de respaldo, {photos} en Fotos",
        "same_content": "idéntico a {other} (el mismo archivo está dos veces en Fotos)",
        "companion_name": "debería llamarse {name}, como su archivo principal",
    },
}


def unmounted_volume(*paths):
    """Name X when one of the paths is under /Volumes/X/ and that volume isn't mounted, else None."""
    for p in paths:
        parts = (p or "").split("/")
        if len(parts) > 3 and parts[1] == "Volumes" and not os.path.isdir("/Volumes/" + parts[2]):
            return parts[2]


def check_export(db, library, root, rehash=True, progress=None, lang="en", extra_folders=(), skipped=None):
    """Compares Photos (`library`: uuid -> {filename, size, date, video, shared}), the DB and the files under `root`.
    Returns (ok_count, problems) with problems as (kind, file, detail). Read-only: changes no file and no DB."""
    import unicodedata
    text = VERIFY_TEXT.get(lang, VERIFY_TEXT["en"])
    problems = []
    exported = [e for e in db.values() if e.get("exported") and e.get("exported_path") and not e.get("trashed_at")]
    # Files on a disk that isn't plugged in can't be judged: skip them (never "missing", never re-exported) and count per volume.
    if skipped is not None:
        away = {id(e): unmounted_volume(e["exported_path"], e.get("live_video_path"), e.get("raw_path")) for e in exported}
        for name in away.values():
            if name:
                skipped[name] = skipped.get(name, 0) + 1
        exported = [e for e in exported if not away[id(e)]]
    owners = {}
    # A RAW+JPEG replaced by a JPEG-only import owns only its RAW; the JPEG belongs to the new item.
    owned = lambda e: (e.get("raw_path"),) if e.get("replaced_by") else (e["exported_path"], e.get("live_video_path"), e.get("raw_path"))
    for e in exported:
        for p in owned(e):
            if p:
                owners.setdefault(p, []).append(e)
    for path, es in owners.items():
        if len(es) > 1:
            problems.append(("duplicate", path, text["duplicate"].format(n=len(es))))

    # Same SHA-256 = same bytes: Photos holds that file twice (two items). Exports stay one file per item; this only reports it.
    by_hash = {}
    for e in exported:
        for p, h in ((e["exported_path"], e.get("sha256")), (e.get("live_video_path"), e.get("live_video_sha256")),
                     (e.get("raw_path"), e.get("raw_sha256"))):
            if p and h and p in owned(e):
                by_hash.setdefault(h, set()).add(p)  # a set: two items sharing one path is "duplicate", not this
    for paths in by_hash.values():
        first, *rest = sorted(paths, key=lambda p: (len(os.path.basename(p)), p))  # "IMG_1.MOV" before "IMG_1 (1).MOV"
        for p in rest:
            problems.append(("same_content", p, text["same_content"].format(other=os.path.basename(first))))

    total = sum(e.get("size_bytes") or 0 for e in exported)
    done = ok = 0
    for i, e in enumerate(exported, 1):
        path, name = e["exported_path"], os.path.basename(e["exported_path"])
        lib = library.get(e["uuid"])
        found = []
        if e.get("replaced_by"):  # only its RAW is left to check
            found = check_companion(e, os.path.splitext(name)[0], rehash, text, "raw", "missing_raw")
            problems += found
            ok += not found
            continue
        if not os.path.exists(path):
            if e.get("to_delete"):
                if lib is None:  # it left Photos too: nothing left to say
                    continue
                if TO_DELETE_ALBUM in lib.get("albums", ()):
                    problems.append(("to_delete", path, text["to_delete"].format(album=TO_DELETE_ALBUM)))
                    continue
                # Taken out of the album but still in Photos: a missing file again (Fix clears the flag).
            problems.append(("missing_file", path, text["missing_file"]))
            continue
        st = os.stat(path)
        # A JPEG imported by "Replace with JPEG": Photos rewrites it slightly on import (seen: 48 KB smaller), so Photos'
        # size never matches; the SSD file is the camera original and is checked against its size and SHA-256 at export.
        expected = e.get("exported_size") or (None if e.get("replaces") else e.get("size_bytes"))  # None: imported by v0.31
        if expected is not None and st.st_size != expected:
            found.append(("size", text["size_db"].format(disk=st.st_size, db=expected)))
        elif lib and lib["size"] and lib["size"] != st.st_size and not e.get("replaces"):
            found.append(("size", text["size_photos"].format(disk=st.st_size, photos=lib["size"])))
        base, ext = os.path.splitext(name)
        # NFC: macOS file names can store "é" as two characters (NFD) while Photos stores one.
        if unicodedata.normalize("NFC", re.sub(r" \(\d+\)$", "", base) + ext) != unicodedata.normalize("NFC", e["filename"]):
            found.append(("name", text["name"].format(name=e["filename"])))
        date = (lib or {}).get("date") or e.get("date")
        if date and abs(datetime.datetime.fromisoformat(date).timestamp() - st.st_mtime) > 2:
            found.append(("date", text["date"].format(file=f"{datetime.datetime.fromtimestamp(st.st_mtime):%Y-%m-%d %H:%M}", photos=date[:16])))
        if rehash:
            if not e.get("sha256"):
                found.append(("no_hash", text["no_hash"]))
            else:
                try:
                    if sha256_file(path) != e["sha256"]:
                        found.append(("hash", text["hash"]))
                except OSError as err:  # a bad sector or an unplugged SSD: report it and keep checking the rest
                    found.append(("unreadable", text["unreadable"].format(err=err)))
        problems += [(k, path, d) for k, d in found]
        # The app goes by Photos' resources, not by kinds: an exported companion is always checked.
        if "live_photo" in (e.get("kinds") or []) or e.get("live_video_path"):
            cfound = check_companion(e, base, rehash, text, "live_video", "missing_live_video")
            problems += cfound
            found += cfound
        if e.get("raw_size") or e.get("raw_path"):
            cfound = check_companion(e, base, rehash, text, "raw", "missing_raw")
            problems += cfound
            found += cfound
        ok += not found
        done += e.get("size_bytes") or 0
        if progress:
            progress(i, len(exported), done, total)

    # Every video still in Photos (originals, not shared-album copies) must be on the SSD.
    exported_uuids = {e["uuid"] for e in exported}
    for uuid, lib in library.items():
        if lib["video"] and not lib["shared"] and uuid not in exported_uuids:
            why = text["pending"] if uuid in db else text["not_in_db"]
            problems.append(("missing_video", lib["filename"], f"{why} · {lib['date'][:10] if lib['date'] else text['no_date']} · {human_size(lib['size'])}"))

    nfc = lambda p: unicodedata.normalize("NFC", p)
    known = {nfc(p) for p in owners}
    for folder in [os.path.join(root, s) for s in ("Videos", "Photos", os.path.join("Photos", "Live Photos"))] + list(extra_folders):
        for name in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
            path = os.path.join(folder, name)
            if nfc(path) not in known and not name.startswith(".") and not name.endswith(".partial") and not os.path.isdir(path):
                problems.append(("orphan", path, text["orphan"]))
    return ok, problems


def sha256_file(path):
    import hashlib
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while chunk := f.read(8 << 20):
            h.update(chunk)
    return h.hexdigest()


def check_companion(e, photo_base, rehash, text, prefix, missing_kind):
    """A second original exported next to the main file (prefix "live_video" or "raw"): present, named like the main file
    (so importers pair them), the size Photos reports, and unchanged."""
    cpath = e.get(f"{prefix}_path")
    if not cpath or not os.path.exists(cpath):
        return [(missing_kind, e["exported_path"], text[missing_kind])]
    cbase, cext = os.path.splitext(os.path.basename(cpath))
    found = []
    if cbase != photo_base:
        found.append(("name", cpath, text["companion_name"].format(name=photo_base + cext)))
    expected = e.get(f"{prefix}_size")
    if expected and os.path.getsize(cpath) != expected:
        found.append(("size", cpath, text["size_companion"].format(disk=os.path.getsize(cpath), photos=expected)))
    if rehash and e.get(f"{prefix}_sha256"):
        try:
            if sha256_file(cpath) != e[f"{prefix}_sha256"]:
                found.append(("hash", cpath, text["hash"]))
        except OSError as err:
            found.append(("unreadable", cpath, text["unreadable"].format(err=err)))
    return found


def verify(root, rehash=True, lang="en", extra_folders=()):
    say("reading")
    flagged = {u for u, e in load_db().items() if e.get("to_delete")}  # albums are slow to read: only for these
    library = {p.uuid: {"filename": p.original_filename, "size": p.original_filesize or 0, "video": p.ismovie,
                        "shared": bool(p.shared), "date": p.date.isoformat() if p.date else None,
                        "albums": p.albums if p.uuid in flagged else ()}
               for p in open_photos_db().photos()}
    print(f"Loaded {len(library)} items from library.", file=sys.stderr)
    last = [0.0]

    def progress(i, n, done, total):
        import time
        if time.time() - last[0] > 2 or i == n:
            last[0] = time.time()
            print(f"Checked {i}/{n} files · {human_size(done)} of {human_size(total)}", file=sys.stderr)

    skipped = {}
    ok, problems = check_export(load_db(), library, root, rehash, progress, lang, extra_folders, skipped)
    for name, n in skipped.items():
        print("SKIPPED\t" + VERIFY_TEXT.get(lang, VERIFY_TEXT["en"])["not_connected"].format(n=n, name=name))
    os.makedirs(VERIFY_LOG_DIR, exist_ok=True)
    log = os.path.join(VERIFY_LOG_DIR, f"verify-{datetime.datetime.now():%Y-%m-%d-%H%M}.txt")
    with open(log, "w") as f:
        for kind, path, detail in problems:
            line = f"PROBLEM\t{kind}\t{path}\t{detail}"
            print(line)
            f.write(line + "\n")
    print(f"Verify complete: {ok} ok, {len(problems)} problems. Log: {log}", file=sys.stderr)


VIDEO_EXTENSIONS = ("mov", "mp4", "m4v")  # as file_ext().lower() gives them


def _find_atom(f, start, end, name):
    """Offset and end of the first atom `name` between start and end, or None. Atom = 4-byte size + 4-char type."""
    import struct
    while start + 8 <= end:
        f.seek(start)
        size, kind = struct.unpack(">I4s", f.read(8))
        head = 8
        if size == 1:
            size, head = struct.unpack(">Q", f.read(8))[0], 16
        elif size == 0:
            size = end - start
        if size < head:
            return None
        if kind == name:
            return start + head, min(start + size, end)
        start += size
    return None


def mov_info(path):
    """(duration seconds, creation time as a Unix timestamp) from a QuickTime/MP4 mvhd atom; either is None when unknown.
    Never raises: anything odd means unknown, and unknown keeps the file."""
    import struct
    try:
        with open(path, "rb") as f:
            end = os.fstat(f.fileno()).st_size
            moov = _find_atom(f, 0, end, b"moov")
            mvhd = moov and _find_atom(f, moov[0], moov[1], b"mvhd")
            if not mvhd:
                return None, None
            f.seek(mvhd[0])
            if f.read(1) == b"\x01":
                f.read(3); created, _, scale, dur = struct.unpack(">QQIQ", f.read(28))
            else:
                f.read(3); created, _, scale, dur = struct.unpack(">IIII", f.read(16))
    except (OSError, struct.error):
        return None, None
    return (dur / scale if scale and dur else None), (created - 2082844800 if created else None)  # QuickTime counts from 1904


def compare_folder(db, folder, ssd_connected_root=DEFAULT_EXPORT_DEST, progress=None, lang="en"):
    """Tells, for each photo/video under `folder` (an old drive), whether it is safe elsewhere. Returns a list of
    (group, path, size, detail, ssd_path), group in on_ssd / in_icloud / probably / nowhere;
    ssd_path is the identical SSD copy for on_ssd, or the same-name SSD file for probably, else "". Read-only: changes no file and no DB."""
    import unicodedata
    text = VERIFY_TEXT.get(lang, VERIFY_TEXT["en"])
    key = lambda name: unicodedata.normalize("NFC", name).lower()

    # Index the DB once: files on the SSD by size, and every known name with its size (exported or still in Photos).
    on_ssd, names, raw_by_base = {}, {}, {}  # size -> [(path, sha)]; name -> [(name, size, exported)]; base -> [(main name, size)]
    for e in db.values():
        if e.get("exported") and e.get("exported_path") and not e.get("trashed_at"):
            # A replaced item owns only its RAW (same rule as check_export); the JPEG belongs to the new item.
            if e.get("replaced_by"):
                owned = [(e.get("raw_path"), e.get("raw_size"), e.get("raw_sha256"))]
            else:
                owned = [(e["exported_path"], e.get("exported_size") or e.get("size_bytes"), e.get("sha256")),
                         (e.get("live_video_path"), e.get("live_video_size"), e.get("live_video_sha256")),
                         (e.get("raw_path"), e.get("raw_size"), e.get("raw_sha256"))]
            for path, size, sha in owned:
                if path and size:
                    on_ssd.setdefault(size, []).append((path, sha))
                if path:
                    names.setdefault(key(os.path.basename(path)), []).append((os.path.basename(path), size or 0, True, path))
        elif not e.get("exported") and e.get("in_library") is not False and not e.get("shared"):
            fn = e["filename"]
            names.setdefault(key(fn), []).append((fn, e.get("size_bytes") or 0, False, e.get("duration_seconds")))
            base = os.path.splitext(fn)[0]
            if e.get("raw_size"):
                raw_by_base.setdefault(key(base), []).append((fn, e["raw_size"]))
            if e.get("live_video_size"):
                names.setdefault(key(base + ".mov"), []).append((fn, e["live_video_size"], False, None))

    files, unreadable = [], []
    skip = lambda err: unreadable.append(("nowhere", err.filename, 0, text["unreadable"].format(err=err.strerror or err), ""))
    for dirpath, dirs, filenames in os.walk(folder, onerror=skip):
        dirs[:] = sorted(d for d in dirs if not d.startswith("."))
        files += [os.path.join(dirpath, n) for n in sorted(filenames)
                  if not n.startswith(".") and file_ext(n).lower() in MEDIA_EXTENSIONS]

    hashes = {}  # path -> sha256, so a file is read once even if several items could match it
    def digest(path):
        if path not in hashes:
            hashes[path] = sha256_file(path)
        return hashes[path]

    ssd_root = ssd_connected_root if ssd_connected_root and os.path.isdir(ssd_connected_root) else None
    results = unreadable  # folders os.walk couldn't enter come first: the report must not look complete when it isn't
    for i, path in enumerate(files, 1):
        name = os.path.basename(path)
        try:
            size = os.path.getsize(path)
            group, detail, ssd_path = classify_file(path, size, name, on_ssd, names, raw_by_base, digest, ssd_root, key, text)
        except OSError as err:  # an unreadable file is reported as "nowhere": the safe answer is to keep it
            size, group, detail, ssd_path = 0, "nowhere", text["unreadable"].format(err=err), ""
        results.append((group, path, size, detail, ssd_path))
        if progress:
            progress(i, len(files))
    return results


def classify_file(path, size, name, on_ssd, names, raw_by_base, digest, ssd_root, key, text):
    mine = None  # this file's SHA-256, read only when some exported file has its size
    for ssd_path, sha in on_ssd.get(size, []):
        # The SSD copy must still be there (DB entries outlive deleted files), or "safe to delete" would be a lie.
        if not (ssd_root and os.path.exists(ssd_path) and os.path.getsize(ssd_path) == size):
            continue
        if not sha:  # exported before v0.14: compare with the SSD copy itself
            sha = digest(ssd_path)
        mine = mine or digest(path)
        if mine == sha:
            return "on_ssd", text["on_ssd"].format(name=os.path.basename(ssd_path)), ssd_path
    cands = list(names.get(key(name), []))
    if file_ext(name).lower() in RAW_EXTENSIONS:
        cands += [(fn, sz, False, None) for fn, sz in raw_by_base.get(key(os.path.splitext(name)[0]), [])]
    for n, sz, exported, extra in cands:
        if not exported and sz == size:
            return "in_icloud", text["in_icloud"].format(name=n), ""
    for n, sz, exported, extra in cands:
        if exported and sz == size:
            return "probably", text["probably_content"].format(name=n), extra
    # Same iPhone number but another extension or a very different size is another file (a Live Photo's HEIC vs its MOV).
    proven = None  # (why, SSD path) of the first candidate shown to be another video; used only if none is left that could be the match
    for n, sz, exported, extra in cands:
        if file_ext(n).lower() == file_ext(name).lower() and abs(sz - size) <= sz * 0.1:
            detail = text["probably_ssd" if exported else "probably_photos"].format(name=n, a=human_size(size), b=human_size(sz))
            if file_ext(name).lower() in VIDEO_EXTENSIONS:
                # Reused iPhone numbers: a different length or recording time proves it's another video.
                dur, made = mov_info(path)
                other_dur, other_made = mov_info(extra) if exported else (extra or None, None)
                if dur and other_dur and abs(dur - other_dur) > 1:
                    proven = proven or (text["other_video_length"].format(a=human_duration(dur), b=human_duration(other_dur)), extra if exported else "")
                    continue
                if made and other_made and abs(made - other_made) > 120:
                    fmt = lambda t: datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%d %H:%M")
                    proven = proven or (text["other_video_date"].format(a=fmt(made), b=fmt(other_made)), extra if exported else "")
                    continue
                if dur and other_dur:
                    detail += text["same_duration"].format(d=human_duration(dur))
            return "probably", detail, extra if exported else ""
    return ("nowhere",) + (proven or (text["nowhere_name" if cands else "nowhere"], ""))


def compare_folder_cli(folder, lang="en", root=DEFAULT_EXPORT_DEST):
    if not os.path.isdir(folder):
        sys.exit(f"Not a folder: {folder}")
    import time
    last = [0.0]

    def progress(i, n):
        if time.time() - last[0] > 2 or i == n:
            last[0] = time.time()
            print(f"Compared {i}/{n} files", file=sys.stderr)

    results = compare_folder(load_db(), folder, ssd_connected_root=root, progress=progress, lang=lang)
    os.makedirs(VERIFY_LOG_DIR, exist_ok=True)
    log = os.path.join(VERIFY_LOG_DIR, f"compare-{datetime.datetime.now():%Y-%m-%d-%H%M%S}.txt")
    with open(log, "w") as f:
        for group, path, size, detail, ssd_path in results:
            line = f"RESULT\t{group}\t{path}\t{size}\t{detail}\t{ssd_path}"
            print(line)
            f.write(line + "\n")
    counts = {g: sum(r[0] == g for r in results) for g in ("nowhere", "probably", "in_icloud", "on_ssd")}
    print("Compare complete: " + ", ".join(f"{n} {g}" for g, n in counts.items()) + f". Log: {log}", file=sys.stderr)


def hide_dock_icon():
    """osxphotos loads AppKit, so macOS shows a "Python" app in the Dock while sync/verify run. Background-only hides it.
    Must run before osxphotos is imported. Only for commands that import it: creating NSApplication is itself what puts
    the process in the Dock, so JSON-only commands (run about once a second during exports) must never call this."""
    try:
        from AppKit import NSApplication
        NSApplication.sharedApplication().setActivationPolicy_(2)  # NSApplicationActivationPolicyProhibited
    except ImportError:  # plain python3 without PyObjC (the self-check): nothing to hide
        pass


def main():
    parser = argparse.ArgumentParser(description="Track and report on heavy Photos library items.")
    sub = parser.add_subparsers(dest="command", required=True)

    p_sync = sub.add_parser("sync", help="Scan the Photos library and update the tracker database.")
    p_sync.add_argument("--min-video-mb", type=float, default=VIDEO_THRESHOLD_BYTES / 1024 / 1024, help="Track videos at least this big (0 = all).")
    p_sync.add_argument("--min-photo-mb", type=float, default=PHOTO_THRESHOLD_BYTES / 1024 / 1024, help="Track photos at least this big (0 = all; RAW always tracked).")

    p_export = sub.add_parser("mark-exported", help="Mark an item as exported.")
    p_export.add_argument("uuid", help="UUID of the photo/video.")
    p_export.add_argument("--path", help="Path where the file was exported to.")
    p_export.add_argument("--sha256", help="SHA-256 of the exported file (verified by the app).")
    p_export.add_argument("--video-path", help="Live Photo: path of the exported paired video.")
    p_export.add_argument("--video-sha256", help="Live Photo: SHA-256 of the exported paired video.")
    p_export.add_argument("--raw-path", help="RAW+JPEG: path of the exported RAW.")
    p_export.add_argument("--raw-sha256", help="RAW+JPEG: SHA-256 of the exported RAW.")

    p_batch = sub.add_parser("mark-exported-batch", help="Mark many items as exported from a JSON file (one DB write).")
    p_batch.add_argument("json_file", help="JSON list of {uuid, path, sha256, video_path, video_sha256, raw_path, raw_sha256}.")

    p_rbatch = sub.add_parser("mark-replaced-batch", help="Record many replaced items from a JSON file (one DB write).")
    p_rbatch.add_argument("json_file", help="JSON list of {uuid, new, path, sha256}; RAW-only: {uuid, new, size} with no path.")

    p_replace = sub.add_parser("mark-replaced", help="Record that a RAW+JPEG item was replaced by a JPEG-only import.")
    p_replace.add_argument("old")
    p_replace.add_argument("new")
    p_replace.add_argument("--path", required=True, help="The exported JPEG the new item was imported from.")
    p_replace.add_argument("--sha256", required=True)

    p_keep = sub.add_parser("keep-raw", help="Stop offering Replace with JPEG for these RAW+JPEG items.")
    p_keep.add_argument("uuids", nargs="+")

    p_unmark = sub.add_parser("unmark-exported", help="Mark items as not exported again; their files go to --set-aside.")
    p_unmark.add_argument("uuids", nargs="+")
    p_unmark.add_argument("--set-aside", help="Folder for the old copies (moved, never deleted).")

    p_todel = sub.add_parser("mark-to-delete", help="Flag items now in the Photos \"To Delete\" album (JSON list of {uuid[, path]}).")
    p_todel.add_argument("json_file")

    p_trash = sub.add_parser("trash-ssd", help="Move the backup disk files of items deleted from Photos into --trash/<today>/.")
    p_trash.add_argument("uuids", nargs="+")
    p_trash.add_argument("--trash", required=True)
    p_restore = sub.add_parser("restore-ssd", help="Move trashed files back where they were.")
    p_restore.add_argument("uuids", nargs="+")
    p_purge = sub.add_parser("purge-trash", help="Delete for good what has been in the backup disk trash for --days or more.")
    p_purge.add_argument("--trash", required=True)
    p_purge.add_argument("--days", type=int, required=True)
    p_forget = sub.add_parser("forget", help="Remove never-exported items that are gone from Photos.")
    p_forget.add_argument("uuids", nargs="+")

    p_move = sub.add_parser("move-folder", help="Rename a folder and rewrite every DB path inside it.")
    p_move.add_argument("old")
    p_move.add_argument("new")

    p_relink = sub.add_parser("relink", help="Rewrite every DB path under OLD to NEW (renames nothing on disk).")
    p_relink.add_argument("old")
    p_relink.add_argument("new")

    p_verify = sub.add_parser("verify", help="Check every exported file against Photos and the DB (read-only).")
    p_verify.add_argument("--root", default=DEFAULT_EXPORT_DEST, help=f"Export root (default: {DEFAULT_EXPORT_DEST})")
    p_verify.add_argument("--no-hash", action="store_true", help="Skip re-reading every file (fast check: size, name, date).")
    p_verify.add_argument("--scan", action="append", default=[], help="Another export folder to check for orphans (e.g. the RAW + JPEG folder).")

    p_compare = sub.add_parser("compare-folder", help="Say which files of a folder (an old drive) are already safe on the backup disk or in Photos (read-only).")
    p_compare.add_argument("folder")
    p_compare.add_argument("--root", default=DEFAULT_EXPORT_DEST, help=f"Export root (default: {DEFAULT_EXPORT_DEST})")

    for sp in sub.choices.values():
        sp.add_argument("--lang", default="en", help="Language of the status lines: en or es (the app passes its UI language).")
    args = parser.parse_args()
    global UI_LANG
    UI_LANG = args.lang

    if args.command in ("sync", "verify"):
        hide_dock_icon()
    if args.command == "sync":
        sync(int(args.min_video_mb * 1024 * 1024), int(args.min_photo_mb * 1024 * 1024))
    elif args.command == "mark-exported":
        mark_exported(args.uuid, args.path, args.sha256, args.video_path, args.video_sha256, args.raw_path, args.raw_sha256)
    elif args.command == "mark-exported-batch":
        mark_exported_batch(args.json_file)
    elif args.command == "mark-replaced-batch":
        mark_replaced_batch(args.json_file)
    elif args.command == "mark-replaced":
        mark_replaced(args.old, args.new, args.path, args.sha256)
    elif args.command == "keep-raw":
        keep_raw(args.uuids)
    elif args.command == "unmark-exported":
        unmark_exported(args.uuids, args.set_aside)
    elif args.command == "mark-to-delete":
        mark_to_delete(args.json_file)
    elif args.command == "trash-ssd":
        trash_ssd(args.uuids, args.trash)
    elif args.command == "restore-ssd":
        restore_ssd(args.uuids)
    elif args.command == "purge-trash":
        purge_trash(args.trash, args.days)
    elif args.command == "forget":
        forget(args.uuids)
    elif args.command == "relink":
        relink(args.old, args.new)
    elif args.command == "move-folder":
        move_folder(args.old, args.new)
    elif args.command == "verify":
        verify(args.root, rehash=not args.no_hash, lang=args.lang, extra_folders=args.scan)
    elif args.command == "compare-folder":
        compare_folder_cli(args.folder, lang=args.lang, root=args.root)


if __name__ == "__main__":
    main()
