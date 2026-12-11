#!/usr/bin/env python3
"""Read-only MCP server (stdio, JSON-RPC 2.0) for Photos Tracker. Standard library only.

Reads the tracker DB, activity.json, the export and Verify logs and the app's defaults. It writes nothing itself. The only
actions are pause_export and resume_export: they send one JSON line to a Unix socket (control.sock next to the DB, 0600,
and the app also checks the peer's uid), which pauses or resumes the export queue the user already started. Only the user's
own processes can reach it; web pages cannot. Nothing else can be started, added or deleted. The app creates the socket only
while Settings -> Advanced -> "Allow the MCP server" is on (default off); when off, every tool answers with a message.
Env (same as photos_tracker.py): PHOTOS_TRACKER_DB, PHOTOS_TRACKER_LOG_DIR; PHOTOS_TRACKER_PREFS = a plist to read
instead of the app's live defaults; PHOTOS_TRACKER_CONTROL_SOCKET = socket path instead of the default.
"""
import datetime
import json
import os
import plistlib
import socket
import subprocess
import sys
import threading

import photos_tracker as pt  # same folder: reuses the path constants and load_db

PROTOCOL = "2025-06-18"
BUNDLE_ID = "com.amauryvela.PhotosTracker"
APPLE_EPOCH = 978307200  # activity.json dates are seconds since 2001-01-01

_cache = {"mtime": None, "db": {}}


def db():
    """The DB, re-read only when the file changed (it can be tens of MB and is written atomically)."""
    try:
        m = os.stat(pt.DB_PATH).st_mtime
    except OSError:
        return {}
    if _cache["mtime"] != m:
        _cache.update(mtime=m, db=pt.load_db())
    return _cache["db"]


def prefs():
    path = os.environ.get("PHOTOS_TRACKER_PREFS")
    try:
        if path:
            return plistlib.load(open(path, "rb"))
        # `defaults export` sees values the app has not flushed to the plist file yet
        return plistlib.loads(subprocess.run(["defaults", "export", BUNDLE_ID, "-"], capture_output=True, timeout=5, check=True).stdout)
    except Exception:
        return {}


def path_exists(path, timeout=3):
    """A stalled SMB share blocks stat forever: ask from a thread. True, False, or None for no answer."""
    out = []
    t = threading.Thread(target=lambda: out.append(os.path.exists(path)), daemon=True)
    t.start()
    t.join(timeout)
    return out[0] if out else None


def is_pending(it):  # same as Item.isPending in Store.swift: keep the two in step (a test pins every field)
    return (it.get("shared") is not True and not it.get("exported") and it.get("in_library") is not False and not it.get("replaced_by")
            and not it.get("trashed_in_photos") and not it.get("shared_with_you"))


def in_lib(it):  # the library scope the app's footer totals use
    return it.get("shared") is not True and it.get("in_library") is not False


def total_size(it):  # same as Item.totalSize in Store.swift
    if it.get("replaced_by"):
        return it.get("raw_size") or 0
    return (it.get("size_bytes") or 0) + (it.get("raw_size") or 0) + (it.get("live_video_size") or 0)


def kind(it):
    if "raw_jpeg" in (it.get("kinds") or []) and not it.get("keep_raw"):
        return "raw_jpeg"
    return "video" if it.get("type") == "video" else "photo"


def brief(it):
    return {"id": it.get("uuid"), "filename": it.get("filename"), "date": (it.get("date") or "")[:10],
            "size": pt.human_size(total_size(it)), "exported": bool(it.get("exported")), "export_path": it.get("exported_path")}


def clamp(args, key, default, top):
    try:
        return max(1, min(int(args.get(key, default)), top))
    except (TypeError, ValueError):
        return default


def tool_status(args):
    items, p = db().values(), prefs()
    lib = [i for i in items if in_lib(i)]
    pending = [i for i in items if is_pending(i)]
    root = p.get("exportRoot") or pt.DEFAULT_EXPORT_DEST
    return {"queue_length": len(p.get("exportQueue") or []), "paused": bool(p.get("exportPaused")), "destination": root, "destination_reachable": path_exists(root),
            "auto_backup": bool(p.get("autoBackup")), "max_concurrent_exports": p.get("maxConcurrentExports"),
            "last_sync": max((i.get("last_seen") or "" for i in items), default="") or None,
            "items": len(lib), "exported": sum(1 for i in lib if i.get("exported")), "pending": len(pending),
            "library_bytes": sum(map(total_size, lib)), "exported_bytes": sum(total_size(i) for i in lib if i.get("exported")),
            "pending_bytes": sum(map(total_size, pending))}


def tool_pending_summary(args):
    pending = [i for i in db().values() if is_pending(i)]
    by = {k: {"count": 0, "bytes": 0} for k in ("video", "photo", "raw_jpeg")}
    for i in pending:
        by[kind(i)]["count"] += 1
        by[kind(i)]["bytes"] += total_size(i)
    n = clamp(args, "largest", 10, 50)
    return {"pending": len(pending), "by_kind": by, "largest": [brief(i) for i in sorted(pending, key=total_size, reverse=True)[:n]]}


def tool_recent_activity(args):
    try:
        entries = json.load(open(os.path.join(os.path.dirname(pt.DB_PATH), "activity.json")))
    except (OSError, ValueError):
        return []
    entries.sort(key=lambda e: e.get("date", 0), reverse=True)  # the app inserts newest first; don't rely on it
    out = []
    for e in entries[:clamp(args, "count", 10, 50)]:
        when = datetime.datetime.fromtimestamp(e.get("date", 0) + APPLE_EPOCH).isoformat(timespec="seconds")
        out.append({"date": when, "title": e.get("title"), "summary": e.get("summary"), "lines": (e.get("lines") or [])[:5]})
    return out


def tool_recent_errors(args):
    try:
        lines = open(os.path.join(pt.VERIFY_LOG_DIR, "export-errors.log"), errors="replace").read().splitlines()
    except OSError:
        return []
    return lines[-clamp(args, "count", 20, 200):]


def tool_search_items(args):
    q = str(args.get("query", "")).lower()
    if not q:
        raise ValueError("query is required")
    n = clamp(args, "limit", 20, 100)
    hits = [i for i in db().values() if q in (i.get("filename") or "").lower()]
    return {"matches": len(hits), "shown": min(n, len(hits)), "items": [brief(i) for i in hits[:n]]}


def split(items, key, n):
    """Backed up vs pending per group (key returns a list of group names), biggest pending first, top n."""
    groups = {}
    for i in items:
        for g in key(i) or ["(none)"]:
            row = groups.setdefault(g, {"backed_up": 0, "backed_up_gb": 0, "pending": 0, "pending_gb": 0})
            side = "backed_up" if i.get("exported") else "pending" if is_pending(i) else None
            if side:
                row[side] += 1
                row[side + "_gb"] += total_size(i)
    rows = [dict(group=g, **{k: (round(v / 1e9, 2) if k.endswith("_gb") else v) for k, v in r.items()}) for g, r in groups.items()]
    return sorted(rows, key=lambda r: (-r["pending_gb"], -r["pending"], r["group"]))[:n]


def tool_breakdown(args):
    by = args.get("by", "year")
    keys = {"year": lambda i: [(i.get("date") or "")[:4] or "unknown"], "kind": lambda i: [kind(i)], "album": lambda i: i.get("albums") or []}
    if by not in keys:
        raise ValueError("by must be year, kind or album")
    return {"by": by, "groups": split([i for i in db().values() if in_lib(i)], keys[by], clamp(args, "limit", 30, 100))}


def tool_album_status(args):
    q = str(args.get("album", "")).lower()
    if not q:
        raise ValueError("album is required")
    items = [i for i in db().values() if in_lib(i) and q in [a.lower() for a in i.get("albums") or []]]
    row = split(items, lambda i: ["x"], 1)
    pending = [i for i in items if is_pending(i)]
    return {"items": len(items), **{k: v for k, v in (row[0] if row else {}).items() if k != "group"},
            "largest_pending": [brief(i) for i in sorted(pending, key=total_size, reverse=True)[:clamp(args, "limit", 5, 20)]]}


def tool_library_health(args):
    """Same rules as Item.missingCompanion in Store.swift, plus files with no hash and failures from the error log."""
    exp = [i for i in db().values() if i.get("exported") and i.get("in_library") is not False and not i.get("replaced_by") and not i.get("replaces")]
    raw = [i for i in exp if (i.get("raw_size") or 0) > 0 and not i.get("raw_path")]
    live = [i for i in exp if "live_photo" in (i.get("kinds") or []) and not i.get("live_video_path")]
    nohash = [i for i in db().values() if i.get("exported") and i.get("exported_path") and not i.get("sha256")]
    failed, known = set(), db()
    try:
        for line in open(os.path.join(pt.VERIFY_LOG_DIR, "export-errors.log"), errors="replace"):
            f = line.split("\t")
            if len(f) > 2 and f[2] in known and not known[f[2]].get("exported"):
                failed.add(f[2])  # failed once and still not backed up
    except OSError:
        pass
    n = clamp(args, "limit", 5, 20)
    sample = lambda xs: [brief(i) for i in xs[:n]]
    return {"missing_raw": {"count": len(raw), "items": sample(raw)}, "missing_live_video": {"count": len(live), "items": sample(live)},
            "exported_without_sha256": {"count": len(nohash), "items": sample(nohash)},
            "failed_and_still_pending": {"count": len(failed), "items": sample([known[u] for u in sorted(failed)])}}


def tool_last_verify(args):
    try:
        logs = sorted(f for f in os.listdir(pt.VERIFY_LOG_DIR) if f.startswith("verify-") and f.endswith(".txt"))
    except OSError:
        logs = []
    if not logs:
        return {"found": False}
    path = os.path.join(pt.VERIFY_LOG_DIR, logs[-1])
    kinds, sample = {}, []
    for line in open(path, errors="replace"):
        f = line.rstrip("\n").split("\t")
        if len(f) >= 3 and f[0] == "PROBLEM":
            kinds[f[1]] = kinds.get(f[1], 0) + 1
            if len(sample) < clamp(args, "limit", 10, 50):
                sample.append(f[2] + (": " + f[3] if len(f) > 3 else ""))
    # the log lists problems only: an empty one means the run was clean
    return {"found": True, "log": logs[-1], "ran_at": datetime.datetime.fromtimestamp(os.stat(path).st_mtime).isoformat(timespec="seconds"),
            "problems": sum(kinds.values()), "by_kind": kinds, "sample": sample}


def tool_replace_candidates(args):
    """Info only. Same gates as replacePlan in ReplaceWithJPEG.swift; it never acts."""
    items = list(db().values())
    shots = {((i.get("filename") or "").rsplit(".", 1)[0].lower(), (i.get("date") or "")[:19]) for i in items
             if in_lib(i) and not i.get("replaces") and i.get("date") and "raw_jpeg" not in (i.get("kinds") or []) and "raw" not in (i.get("kinds") or [])
             and (i.get("filename") or "").rsplit(".", 1)[-1].lower() in ("jpg", "jpeg", "heic")}
    ok, edited = [], 0
    for i in items:
        ks = i.get("kinds") or []
        raw_only = "raw" in ks and "raw_jpeg" not in ks
        if not (in_lib(i) and (raw_only or "raw_jpeg" in ks)) or i.get("keep_raw") or i.get("replaced_by") or i.get("trashed_in_photos") or i.get("shared_with_you"):
            continue
        if not (i.get("exported") and i.get("exported_path") and i.get("sha256") and (raw_only or (i.get("raw_path") and i.get("raw_sha256")))):
            continue
        if raw_only and ((i.get("filename") or "").rsplit(".", 1)[0].lower(), (i.get("date") or "")[:19]) in shots:
            continue
        if i.get("edited"):
            edited += 1
        else:
            ok.append(i)
    freed = lambda i: i.get("raw_size") or (i.get("size_bytes") or 0 if "raw" in (i.get("kinds") or []) and "raw_jpeg" not in (i.get("kinds") or []) else 0)
    return {"candidates": len(ok), "frees_icloud_gb": round(sum(map(freed, ok)) / 1e9, 2), "edited_in_photos_skipped": edited,
            "largest": [dict(brief(i), frees=pt.human_size(freed(i))) for i in sorted(ok, key=freed, reverse=True)[:clamp(args, "limit", 10, 50)]]}


def tool_auto_backup(args):
    p = prefs()
    last, hours = p.get("autoBackupLastRun"), p.get("autoBackupIntervalHours", 3)
    root = p.get("exportRoot") or pt.DEFAULT_EXPORT_DEST
    reachable = path_exists(root)
    nxt = last + datetime.timedelta(hours=hours) if last and hours < 24 else None  # a daily interval means "once per calendar day"
    blocking = [] if p.get("autoBackup") else ["turned off"]
    if reachable is not True:
        blocking.append("destination not reachable")
    if p.get("autoBackup") and nxt and nxt > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None):
        blocking.append("waiting for the interval")
    # not stored by the app, so not reported: whether the Mac is on power or Time Machine is running right now
    return {"enabled": bool(p.get("autoBackup")), "interval_hours": hours, "last_run_utc": last.isoformat(timespec="seconds") if last else None,
            "next_due_utc": nxt.isoformat(timespec="seconds") if nxt else None, "only_on_power": p.get("autoBackupOnlyOnPower", True),
            "wait_for_time_machine": bool(p.get("autoBackupWaitTimeMachine")), "blocking_now": blocking}


def tool_added_since(args):
    since = str(args.get("since", ""))[:10]
    if len(since) != 10:
        raise ValueError("since must be a date like 2026-12-01")
    new = [i for i in db().values() if (i.get("first_seen") or "")[:10] >= since]
    by = {k: {"count": 0, "bytes": 0} for k in ("video", "photo", "raw_jpeg")}
    for i in new:
        by[kind(i)]["count"] += 1
        by[kind(i)]["bytes"] += total_size(i)
    new.sort(key=lambda i: i.get("first_seen") or "", reverse=True)
    return {"since": since, "added": len(new), "by_kind": by, "newest": [dict(brief(i), first_seen=i.get("first_seen")) for i in new[:clamp(args, "limit", 10, 50)]]}


def control(cmd):
    """Send one JSON line to the app's control socket and return its one-line answer."""
    path = os.environ.get("PHOTOS_TRACKER_CONTROL_SOCKET") or os.path.join(os.path.dirname(pt.DB_PATH), "control.sock")
    if len(path.encode()) >= 104:  # sun_path limit on macOS
        raise ValueError(f"Socket path too long (max 103 bytes): {path}")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(5)
        try:
            s.connect(path)
        except (FileNotFoundError, ConnectionRefusedError):
            return {"ok": False, "error": "Spare Roll isn't running; open it first."}  # never launch the app from here
        s.sendall(json.dumps({"cmd": cmd}).encode() + b"\n")
        data = b""
        while not data.endswith(b"\n") and len(data) < 4096:
            chunk = s.recv(1024)
            if not chunk:
                break
            data += chunk
    return json.loads(data)


def set_paused(want):
    return control("pause" if want else "resume")


def tool_pause_export(args):
    return set_paused(True)


def tool_resume_export(args):
    return set_paused(False)


def obj(props=None, required=()):
    return {"type": "object", "properties": props or {}, "required": list(required)}


def num(text):
    return {"type": "integer", "description": text}


TOOLS = {
    "status": (tool_status, "Backup status: export queue length, whether the destination folder is reachable, last sync time, "
               "and totals (items, exported, pending, bytes) for the library scope.", obj()),
    "pending_summary": (tool_pending_summary, "Items not yet backed up (library scope, still in Photos): count and bytes by kind "
                        "(video, photo, raw_jpeg), plus the largest ones.", obj({"largest": num("How many of the largest to list (default 10, max 50)")})),
    "recent_activity": (tool_recent_activity, "The last entries of the app's activity log (replace, compare, copy, disk changes), newest first.",
                        obj({"count": num("Entries to return (default 10, max 50)")})),
    "recent_errors": (tool_recent_errors, "The last lines of the export error log (tab-separated: time, file, uuid, size, error, message).",
                      obj({"count": num("Lines to return (default 20, max 200)")})),
    "search_items": (tool_search_items, "Find tracked items by filename substring (case-insensitive): id, filename, date, size, "
                     "exported flag and export path.", obj({"query": {"type": "string", "description": "Part of the filename"},
                                                           "limit": num("Max results (default 20, max 100)")}, ["query"])),
    "breakdown": (tool_breakdown, "Backed up vs pending, in items and GB, grouped by year, kind (video, photo, raw_jpeg) or album. Biggest pending first.",
                  obj({"by": {"type": "string", "enum": ["year", "kind", "album"], "description": "Grouping (default year)"}, "limit": num("Groups to return (default 30, max 100)")})),
    "album_status": (tool_album_status, "One album: items, backed up vs pending (count and GB) and its largest pending items. Exact album name, any case.",
                     obj({"album": {"type": "string", "description": "Album name"}, "limit": num("Largest pending to list (default 5, max 20)")}, ["album"])),
    "library_health": (tool_library_health, "Possible problems in what is marked backed up: RAW or Live Photo video missing, no sha256, and items that failed "
                       "(per the error log) and are still pending. Counts plus a few examples.", obj({"limit": num("Examples per check (default 5, max 20)")})),
    "last_verify": (tool_last_verify, "Result of the latest Verify run, read from its log: problem count by kind and a few examples. "
                    "The log lists problems only, so zero problems means a clean run.", obj({"limit": num("Examples to list (default 10, max 50)")})),
    "replace_candidates": (tool_replace_candidates, "RAW+JPEG pairs (and RAW-only photos) that Replace with JPEG could handle, and the iCloud GB it would free. "
                           "Information only: it never replaces anything.", obj({"limit": num("Largest to list (default 10, max 50)")})),
    "auto_backup": (tool_auto_backup, "Automatic backup: on or off, interval, last run, next due, and what blocks it now (off, destination missing, interval not elapsed).", obj()),
    "added_since": (tool_added_since, "Items that first appeared in the tracker on or after a date: count and bytes by kind, and the newest ones.",
                    obj({"since": {"type": "string", "description": "Date, YYYY-MM-DD"}, "limit": num("Newest to list (default 10, max 50)")}, ["since"])),
    "pause_export": (tool_pause_export, "Pause the export queue the user already started (the file downloading now restarts from zero on "
                     "resume). Cannot start exports. Returns the resulting paused state and queue length.", obj()),
    "resume_export": (tool_resume_export, "Resume a paused export queue. Only restarts jobs already queued; cannot add items or start new "
                      "exports. Returns the resulting paused state and queue length.", obj()),
}
ACTION_HINTS = {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True}
ACTIONS = {"pause_export", "resume_export"}


def handle(msg):
    """Returns the response dict, or None for notifications."""
    method, mid = msg.get("method"), msg.get("id")
    if mid is None:
        return None
    ok = lambda result: {"jsonrpc": "2.0", "id": mid, "result": result}
    err = lambda code, text: {"jsonrpc": "2.0", "id": mid, "error": {"code": code, "message": text}}
    if method == "initialize":
        return ok({"protocolVersion": PROTOCOL, "capabilities": {"tools": {}}, "serverInfo": {"name": "photos-tracker", "version": "1.0"}})
    if method == "ping":
        return ok({})
    if method == "tools/list":
        return ok({"tools": [{"name": n, "description": d, "inputSchema": s, "annotations": ACTION_HINTS if n in ACTIONS else {"readOnlyHint": True}} for n, (_, d, s) in TOOLS.items()]})
    if method == "tools/call":
        params = msg.get("params") or {}
        if params.get("name") not in TOOLS:
            return err(-32602, f"Unknown tool: {params.get('name')}")
        if not prefs().get("mcpEnabled"):  # opt-in: the app's Settings toggle
            return ok({"content": [{"type": "text", "text": "The MCP server is turned off in Spare Roll → Settings → Advanced. Turn on \"Allow the MCP server\" to use it."}], "isError": True})
        try:
            text, bad = json.dumps(TOOLS[params["name"]][0](params.get("arguments") or {}), ensure_ascii=False), False
        except Exception as e:  # tool failures are results, not protocol errors
            text, bad = f"{type(e).__name__}: {e}", True
        return ok({"content": [{"type": "text", "text": text}], "isError": bad})
    return err(-32601, f"Method not found: {method}")


def main():
    for line in sys.stdin:
        if not line.strip():
            continue
        try:
            resp = handle(json.loads(line))
        except (ValueError, AttributeError):  # bad JSON, or JSON that is not an object
            resp = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}}
        if resp:
            sys.stdout.write(json.dumps(resp) + "\n")
            sys.stdout.flush()


if __name__ == "__main__":
    main()
