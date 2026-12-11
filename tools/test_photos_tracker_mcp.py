"""Self-check for scripts/photos_tracker_mcp.py against a throwaway DB and folder. Never touches production.
Run: python3 tools/test_photos_tracker_mcp.py"""
import json, os, plistlib, socket, subprocess, sys, tempfile, threading
script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scripts", "photos_tracker_mcp.py")

with tempfile.TemporaryDirectory() as d:
    db = os.path.join(d, "db.json")
    json.dump({
        "A": {"uuid": "A", "filename": "Beach.MOV", "type": "video", "size_bytes": 500, "date": "2024-01-02T00:00:00+00:00", "last_seen": "2026-01-01T10:00:00"},
        "B": {"uuid": "B", "filename": "beach2.JPG", "type": "photo", "size_bytes": 20, "exported": True, "exported_path": "/x/beach2.JPG", "last_seen": "2026-02-01T10:00:00"},
        "C": {"uuid": "C", "filename": "shared.JPG", "type": "photo", "size_bytes": 99, "shared": True},
    }, open(db, "w"))
    plistlib.dump({"exportRoot": d, "exportQueue": ["A", "B"], "autoBackup": True, "mcpEnabled": True}, open(os.path.join(d, "prefs.plist"), "wb"))
    env = dict(os.environ, PHOTOS_TRACKER_DB=db, PHOTOS_TRACKER_LOG_DIR=d, PHOTOS_TRACKER_PREFS=os.path.join(d, "prefs.plist"))
    open(os.path.join(d, "export-errors.log"), "w").write("t1\nt2\nt3\n")
    reqs = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "status"}},
            {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "search_items", "arguments": {"query": "BEACH"}}},
            {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "pending_summary"}},
            {"jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": {"name": "recent_errors", "arguments": {"count": 2}}}]
    r = subprocess.run([sys.executable, script], input="\n".join(map(json.dumps, reqs)) + "\n", env=env, capture_output=True, text=True, timeout=30)
    assert r.returncode == 0, r.stderr
    out = {m["id"]: m for m in map(json.loads, r.stdout.splitlines())}
    assert set(out) == {1, 2, 3, 4, 5, 6}, "the notification gets no reply"
    assert out[1]["result"]["protocolVersion"] == "2025-06-18"
    assert {t["name"] for t in out[2]["result"]["tools"]} == {"status", "pending_summary", "recent_activity", "recent_errors", "search_items", "pause_export", "resume_export",
                                                              "breakdown", "album_status", "library_health", "last_verify", "replace_candidates", "auto_backup", "added_since"}
    ann = {t["name"]: t["annotations"] for t in out[2]["result"]["tools"]}
    assert ann["pause_export"] == ann["resume_export"] == {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True} and ann["status"] == {"readOnlyHint": True}
    call = lambda i: json.loads(out[i]["result"]["content"][0]["text"])
    s = call(3)
    assert (s["queue_length"], s["items"], s["exported"], s["pending"], s["pending_bytes"], s["destination_reachable"]) == (2, 2, 1, 1, 500, True), s
    assert s["last_sync"] == "2026-02-01T10:00:00" and s["auto_backup"], s
    m = call(4)
    assert m["matches"] == 2 and {i["id"] for i in m["items"]} == {"A", "B"}, m
    assert call(5)["by_kind"]["video"] == {"count": 1, "bytes": 500}
    assert call(6) == ["t2", "t3"]
    assert s["paused"] is False
    # pause/resume over a fake control socket: exact request sent, answer passed through
    plist = os.path.join(d, "prefs.plist")
    sys.path.insert(0, os.path.dirname(script))
    sock = os.path.join(d, "control.sock")
    os.environ.update(env, PHOTOS_TRACKER_CONTROL_SOCKET=sock)
    import photos_tracker_mcp as m
    assert m.control("pause") == {"ok": False, "error": "Spare Roll isn't running; open it first."}  # no socket file
    srv = socket.socket(socket.AF_UNIX); srv.bind(sock); srv.listen(1)
    got = []
    def serve():
        for _ in range(2):
            c, _ = srv.accept()
            got.append(c.makefile().readline())
            c.sendall(b'{"ok":true,"paused":%s,"queue_length":3}\n' % (b"true" if len(got) == 1 else b"false"))
            c.close()
    t = threading.Thread(target=serve); t.start()
    assert m.tool_pause_export({}) == {"ok": True, "paused": True, "queue_length": 3}
    assert m.tool_resume_export({}) == {"ok": True, "paused": False, "queue_length": 3}
    t.join()
    assert [json.loads(x) for x in got] == [{"cmd": "pause"}, {"cmd": "resume"}] and got[0].endswith("\n"), got
    srv.close()
    assert m.control("pause")["ok"] is False  # stale socket file, nobody listening: refused
    os.environ["PHOTOS_TRACKER_CONTROL_SOCKET"] = os.path.join(d, "x" * 120)
    try:
        m.control("pause"); raise SystemExit("long path accepted")
    except ValueError as e:
        assert "too long" in str(e)
    # is_pending must match Item.isPending in Store.swift: each exclusion on its own
    base = {"uuid": "P", "filename": "p.JPG", "type": "photo"}
    assert m.is_pending(base)
    for field, val in (("shared", True), ("exported", True), ("in_library", False), ("replaced_by", "X"), ("trashed_in_photos", True), ("shared_with_you", True)):
        assert not m.is_pending(dict(base, **{field: val})), field
    # read-only tools against a throwaway DB
    import datetime
    raw = {"kinds": ["raw_jpeg"], "exported": True, "exported_path": "/x/r.JPG", "sha256": "h", "raw_size": 400, "size_bytes": 100, "date": "2024-05-05T10:00:00", "first_seen": "2026-12-05T00:00:00"}
    json.dump({
        "A": {"uuid": "A", "filename": "a.MOV", "type": "video", "size_bytes": 500, "date": "2024-01-02T00:00:00", "albums": ["Trip"], "first_seen": "2026-11-01T00:00:00"},
        "B": {"uuid": "B", "filename": "b.JPG", "type": "photo", "size_bytes": 20, "exported": True, "exported_path": "/x/b", "date": "2023-02-02T00:00:00", "albums": ["Trip", "Pets"]},
        "T": {"uuid": "T", "filename": "t.JPG", "type": "photo", "size_bytes": 7, "trashed_in_photos": True, "date": "2024-02-02T00:00:00"},
        "R1": dict(raw, uuid="R1", filename="r1.ARW", raw_path="/x/r1.ARW", raw_sha256="g"),
        "R2": dict(raw, uuid="R2", filename="r2.ARW"),  # RAW missing on the backup
        "R3": dict(raw, uuid="R3", filename="r3.ARW", raw_path="/x/r3.ARW", raw_sha256="g", edited=True),
        "L": {"uuid": "L", "filename": "l.HEIC", "type": "photo", "kinds": ["live_photo"], "exported": True, "exported_path": "/x/l", "sha256": "h", "size_bytes": 5},
    }, open(db, "w"))
    os.utime(db, (1, 1)); os.utime(db)  # the DB cache keys on mtime
    open(os.path.join(d, "export-errors.log"), "w").write("t\tA.MOV\tA\t5\te\tmsg\nt\tB\tB\t5\te\tmsg\n")
    open(os.path.join(d, "verify-2026-12-01-1010.txt"), "w").write("PROBLEM\tmissing\t/x/a\tgone\nPROBLEM\tmissing\t/x/b\tgone\nPROBLEM\tduplicate\t/x/c\t2\n")
    plistlib.dump({"exportRoot": d, "mcpEnabled": True, "autoBackup": True, "autoBackupIntervalHours": 3,
                   "autoBackupLastRun": datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)}, open(plist, "wb"))
    bd = m.tool_breakdown({"by": "album"})["groups"]
    assert bd[0] == {"group": "Trip", "backed_up": 1, "backed_up_gb": 0.0, "pending": 1, "pending_gb": 0.0}, bd
    assert {g["group"]: (g["backed_up"], g["pending"]) for g in m.tool_breakdown({"by": "year"})["groups"]}["2024"] == (3, 1), m.tool_breakdown({})  # T is not pending
    assert m.tool_album_status({"album": "pets"})["backed_up"] == 1
    h = m.tool_library_health({})
    assert (h["missing_raw"]["count"], h["missing_live_video"]["count"], h["exported_without_sha256"]["count"], h["failed_and_still_pending"]["count"]) == (1, 1, 1, 1), h
    v = m.tool_last_verify({})
    assert v["problems"] == 3 and v["by_kind"] == {"missing": 2, "duplicate": 1}, v
    rc = m.tool_replace_candidates({})
    assert rc["candidates"] == 1 and rc["edited_in_photos_skipped"] == 1 and rc["frees_icloud_gb"] == 0.0, rc
    ab = m.tool_auto_backup({})
    assert ab["enabled"] and ab["blocking_now"] == ["waiting for the interval"], ab
    st = m.tool_status({})  # T (Recently Deleted) must not count as pending, as in the app
    assert st["pending"] == 1 and st["exported"] == 5, st
    assert m.tool_added_since({"since": "2026-12-01"})["added"] == 3
    # opt-in: with the setting off (or missing) every tool, read-only ones too, only returns the "turned off" message
    plistlib.dump({"exportQueue": ["A"]}, open(plist, "wb"))
    for name in ("status", "pause_export"):
        r = m.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name}})["result"]
        assert r["isError"] and "turned off" in r["content"][0]["text"] and "queue_length" not in r["content"][0]["text"], r
print("ok")
