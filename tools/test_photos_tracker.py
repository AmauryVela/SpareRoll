"""Self-check for scripts/photos_tracker.py against a throwaway DB. Never touches production.
Run: python3 tools/test_photos_tracker.py"""
import datetime, json, os, subprocess, sys, tempfile
here = os.path.dirname(os.path.abspath(__file__))
script = os.path.join(here, "..", "scripts", "photos_tracker.py")
icloud = os.path.expanduser("~/Library/Mobile Documents/com~apple~CloudDocs/Spare Roll/heavy_photos_db.json")
icloud_before = os.path.getmtime(icloud) if os.path.exists(icloud) else None

with tempfile.TemporaryDirectory() as d:
    db = os.path.join(d, "test_db.json")
    json.dump({"U1": {"uuid": "U1", "filename": "a.mov", "exported": False}}, open(db, "w"))
    env = dict(os.environ, PHOTOS_TRACKER_DB=db)
    r = subprocess.run([sys.executable, script, "mark-exported", "U1", "--path", "/x/a.mov", "--sha256", "abc"], env=env, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    e = json.load(open(db))["U1"]
    assert e["exported"] and e["exported_path"] == "/x/a.mov" and e["sha256"] == "abc", e
    assert not os.path.exists(db + ".tmp")
    r = subprocess.run([sys.executable, script, "mark-exported", "NOPE"], env=env, capture_output=True, text=True)
    assert r.returncode != 0, "unknown uuid must fail"
    # mark-exported-batch: one write marks the good uuids, the unknown one fails alone.
    json.dump({u: {"uuid": u, "filename": u + ".mov", "exported": False} for u in ("B1", "B2")}, open(db, "w"))
    bf = os.path.join(d, "batch.json")
    json.dump([{"uuid": "B1", "path": "/x/b1.mov", "sha256": "s1"}, {"uuid": "GONE", "path": "/x/g.mov"},
               {"uuid": "B2", "path": "/x/b2.jpg", "raw_path": "/x/b2.dng", "raw_sha256": "r2"}], open(bf, "w"))
    r = subprocess.run([sys.executable, script, "mark-exported-batch", bf], env=env, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    assert [l.split("\t")[:2] for l in r.stderr.splitlines() if l.startswith("FAIL")] == [["FAIL", "GONE"]], r.stderr
    d2 = json.load(open(db))
    assert d2["B1"]["exported"] and d2["B1"]["exported_path"] == "/x/b1.mov" and d2["B1"]["sha256"] == "s1", d2["B1"]
    assert d2["B2"]["exported"] and d2["B2"]["raw_path"] == "/x/b2.dng" and d2["B2"]["raw_sha256"] == "r2" and "GONE" not in d2, d2
    json.dump({"U1": {"uuid": "U1", "filename": "a.mov", "exported": True, "exported_path": "/x/a.mov", "sha256": "abc"}}, open(db, "w"))
    # unmark-exported: the old copy is moved aside (never deleted, never overwritten) and the item is pending again.
    old_copy, aside = os.path.join(d, "a.mov"), os.path.join(d, "aside")
    open(old_copy, "w").write("old")
    os.makedirs(aside); open(os.path.join(aside, "a.mov"), "w").write("older")
    db_now = json.load(open(db)); db_now["U1"]["exported_path"] = old_copy; json.dump(db_now, open(db, "w"))
    r = subprocess.run([sys.executable, script, "unmark-exported", "U1", "--set-aside", aside], env=env, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    e = json.load(open(db))["U1"]
    assert not e["exported"] and e["exported_path"] is None and "sha256" not in e, e
    assert not os.path.exists(old_copy) and open(os.path.join(aside, "a (1).mov")).read() == "old"
    assert open(os.path.join(aside, "a.mov")).read() == "older"
    # mark-exported with a Live Photo video, then unmark: both files set aside, both fields cleared.
    photo, video = os.path.join(d, "L.HEIC"), os.path.join(d, "L.MOV")
    open(photo, "w").write("p"); open(video, "w").write("v")
    r = subprocess.run([sys.executable, script, "mark-exported", "U1", "--path", photo, "--sha256", "p1", "--video-path", video, "--video-sha256", "v1"], env=env, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    e = json.load(open(db))["U1"]
    assert e["live_video_path"] == video and e["live_video_sha256"] == "v1", e
    r = subprocess.run([sys.executable, script, "unmark-exported", "U1", "--set-aside", aside], env=env, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    e = json.load(open(db))["U1"]
    assert "live_video_path" not in e and "live_video_sha256" not in e and not os.path.exists(video), e
    assert os.path.exists(os.path.join(aside, "L.MOV")) and os.path.exists(os.path.join(aside, "L.HEIC"))
    jpg = os.path.join(d, "Q.JPG"); open(jpg, "w").write("jpeg")
    r = subprocess.run([sys.executable, script, "mark-replaced", "U1", "N9", "--path", jpg, "--sha256", "h"], env=env, capture_output=True, text=True)
    data = json.load(open(db))
    assert r.returncode == 0 and data["U1"]["replaced_by"] == "N9", r.stderr
    assert data["N9"]["exported"] and data["N9"]["exported_path"] == jpg and data["N9"]["size_bytes"] == 4 and data["N9"]["replaces"] == "U1"
    assert not any(k.startswith("raw_") for k in data["N9"]), data["N9"]
    # Redo on N9 (Photos re-paired it with the RAW): N10 now replaces U1 directly and N9 is gone.
    r = subprocess.run([sys.executable, script, "mark-replaced", "N9", "N10", "--path", jpg, "--sha256", "h"], env=env, capture_output=True, text=True)
    data = json.load(open(db))
    assert r.returncode == 0 and "N9" not in data and data["U1"]["replaced_by"] == "N10" and data["N10"]["replaces"] == "U1", r.stderr
    del data["N10"], data["U1"]["replaced_by"]; json.dump(data, open(db, "w"))
    # mark-replaced-batch: one write records the good entries; an unknown original or a missing file fails alone.
    json.dump({u: {"uuid": u, "filename": u + ".arw", "kinds": ["raw_jpeg"], "raw_path": "/x/" + u} for u in ("A1", "A2")}, open(db, "w"))
    bf = os.path.join(d, "rbatch.json")
    json.dump([{"uuid": "A1", "new": "NA1", "path": jpg, "sha256": "h1"}, {"uuid": "GONE", "new": "NG", "path": jpg, "sha256": "h"},
               {"uuid": "A2", "new": "NA2", "path": os.path.join(d, "missing.jpg"), "sha256": "h"}], open(bf, "w"))
    r = subprocess.run([sys.executable, script, "mark-replaced-batch", bf], env=env, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    assert sorted(l.split("\t")[1] for l in r.stderr.splitlines() if l.startswith("FAIL")) == ["A2", "GONE"], r.stderr
    d3 = json.load(open(db))
    assert d3["A1"]["replaced_by"] == "NA1" and d3["NA1"]["replaces"] == "A1" and d3["NA1"]["exported_path"] == jpg, d3
    assert "replaced_by" not in d3["A2"] and "NA2" not in d3 and "NG" not in d3, d3
    # RAW-only (no path): the exported RAW becomes the original's raw_*, and the new JPEG-only item is pending, to be exported next.
    json.dump({"R1": {"uuid": "R1", "filename": "DSC1.ARW", "kinds": ["raw"], "size_bytes": 5000, "exported": True, "exported_path": "/x/DSC1.ARW", "sha256": "rh"},
               "R2": {"uuid": "R2", "filename": "DSC2.ARW", "kinds": ["raw"], "size_bytes": 5, "exported": False}}, open(db, "w"))
    json.dump([{"uuid": "R1", "new": "NR1", "size": "900"}, {"uuid": "R2", "new": "NR2", "size": "9"}], open(bf, "w"))
    r = subprocess.run([sys.executable, script, "mark-replaced-batch", bf], env=env, capture_output=True, text=True)
    assert r.returncode == 0 and [l.split("\t")[1] for l in r.stderr.splitlines() if l.startswith("FAIL")] == ["R2"], r.stderr
    d4 = json.load(open(db))
    assert d4["R1"]["replaced_by"] == "NR1" and d4["R1"]["raw_path"] == "/x/DSC1.ARW" and d4["R1"]["raw_sha256"] == "rh" and d4["R1"]["raw_size"] == 5000, d4["R1"]
    assert "exported_path" not in d4["R1"] and "sha256" not in d4["R1"], d4["R1"]
    n1 = d4["NR1"]
    assert n1["exported"] is False and "exported_path" not in n1 and "sha256" not in n1 and n1["size_bytes"] == 900 and n1["replaces"] == "R1", n1
    assert n1["filename"] == "DSC1.JPG" and n1["kinds"] == [] and not any(k.startswith("raw_") for k in n1), n1
    assert "NR2" not in d4 and "replaced_by" not in d4["R2"], d4
    # RAW-only with a path (the rendered JPEG was saved on the disk first): same raw_* move, but the new item is exported there.
    json.dump({"R1": {"uuid": "R1", "filename": "DSC1.ARW", "kinds": ["raw"], "size_bytes": 5000, "exported": True, "exported_path": "/x/DSC1.ARW", "sha256": "rh"}}, open(db, "w"))
    json.dump([{"uuid": "R1", "new": "NR1", "path": jpg, "sha256": "jh", "size": "900"}], open(bf, "w"))
    r = subprocess.run([sys.executable, script, "mark-replaced-batch", bf], env=env, capture_output=True, text=True)
    assert r.returncode == 0 and "FAIL" not in r.stderr, r.stderr
    d5 = json.load(open(db))
    assert d5["R1"]["raw_path"] == "/x/DSC1.ARW" and d5["R1"]["raw_sha256"] == "rh" and d5["R1"]["raw_size"] == 5000, d5["R1"]
    assert "exported_path" not in d5["R1"] and "sha256" not in d5["R1"], d5["R1"]
    n2 = d5["NR1"]
    assert n2["exported"] is True and n2["exported_path"] == jpg and n2["sha256"] == "jh" and n2["size_bytes"] == os.path.getsize(jpg), n2
    assert n2["filename"] == "DSC1.JPG" and n2["kinds"] == [] and not any(k.startswith("raw_") for k in n2), n2
    json.dump({"U1": {"uuid": "U1", "filename": "a.mov", "exported": False}}, open(db, "w"))
    r = subprocess.run([sys.executable, script, "keep-raw", "U1"], env=env, capture_output=True, text=True)
    assert r.returncode == 0 and json.load(open(db))["U1"]["keep_raw"] is True, r.stderr
    raw = os.path.join(d, "R.DNG"); open(raw, "w").write("r")
    r = subprocess.run([sys.executable, script, "mark-exported", "U1", "--path", photo, "--raw-path", raw, "--raw-sha256", "r1"], env=env, capture_output=True, text=True)
    assert r.returncode == 0 and json.load(open(db))["U1"]["raw_path"] == raw, r.stderr
    open(photo, "w").write("p")
    r = subprocess.run([sys.executable, script, "unmark-exported", "U1", "--set-aside", aside], env=env, capture_output=True, text=True)
    assert r.returncode == 0 and "raw_path" not in json.load(open(db))["U1"] and os.path.exists(os.path.join(aside, "R.DNG")), r.stderr
    r = subprocess.run([sys.executable, script, "unmark-exported", "U1", "NOPE"], env=env, capture_output=True, text=True)
    assert r.returncode != 0, "unknown uuid must fail before changing anything"

# verify: read-only comparison of Photos, the DB and the SSD.
import hashlib, importlib.util, unicodedata
sys.dont_write_bytecode = True  # importing the script must not leave __pycache__ in scripts/ (it ships in the app)
spec = importlib.util.spec_from_file_location("pt", script)
pt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pt)
# move_aside: when a rename fails and the put-back fails too, the file stuck in the folder is reported, not forgotten.
with tempfile.TemporaryDirectory() as root:
    src = [os.path.join(root, n) for n in ("a.jpg", "b.jpg")]
    for f in src: open(f, "w").write("x")
    real, calls = os.rename, []
    def flaky(a, b):  # a.jpg moves; b.jpg fails; the put-back of a.jpg fails
        calls.append(a)
        if a == src[1] or a.startswith(os.path.join(root, "t")): raise OSError(5, "I/O error", a)
        real(a, b)
    os.rename = flaky
    try: moved, err = pt.move_aside(src, os.path.join(root, "t"), "trashed")
    finally: os.rename = real
    assert err and [m[0] for m in moved] == [src[0]] and os.path.exists(moved[0][1]), (moved, err)

with tempfile.TemporaryDirectory() as root:
    os.makedirs(os.path.join(root, "Videos"))
    def put(name, data, ts=1667161930):
        path = os.path.join(root, "Videos", name)
        open(path, "wb").write(data)
        os.utime(path, (ts, ts))
        return path
    date = "2022-10-30T13:32:10-07:00"  # = ts 1667161930
    good = put("A.MOV", b"good")
    nfd = put(unicodedata.normalize("NFD", "Película (1).mov"), b"pel")
    rot = put("B.MOV", b"rotten")
    put("stray.mov", b"x")
    put("C.MOV.partial", b"x")
    db = {
        "U1": {"uuid": "U1", "filename": "A.MOV", "size_bytes": 4, "exported": True, "exported_path": good, "sha256": hashlib.sha256(b"good").hexdigest(), "date": date},
        "U2": {"uuid": "U2", "filename": "Película.mov", "size_bytes": 3, "exported": True, "exported_path": nfd, "sha256": hashlib.sha256(b"pel").hexdigest(), "date": date},
        "U3": {"uuid": "U3", "filename": "B.MOV", "size_bytes": 6, "exported": True, "exported_path": rot, "sha256": hashlib.sha256(b"before").hexdigest(), "date": date},
        "U4": {"uuid": "U4", "filename": "D.MOV", "size_bytes": 9, "exported": True, "exported_path": os.path.join(root, "Videos", "D.MOV"), "date": date},
    }
    lib = lambda name, size, video=True, shared=False: {"filename": name, "size": size, "video": video, "shared": shared, "date": date}
    library = {"U1": lib("A.MOV", 4), "U2": lib("Película.mov", 3), "U3": lib("B.MOV", 6), "U5": lib("E.MOV", 7),
               "U6": lib("F.MOV", 7, shared=True), "U7": lib("G.JPG", 7, video=False)}
    ok, problems = pt.check_export(db, library, root)
    kinds = sorted(k for k, _, _ in problems)
    assert ok == 2, (ok, problems)  # A.MOV, and Película despite NFD + " (1)"
    assert kinds == ["hash", "missing_file", "missing_video", "orphan"], problems
    assert [p for k, p, _ in problems if k == "missing_video"] == ["E.MOV"], problems  # not the shared copy, not the photo
    # Live Photos: photo + paired video in Photos/Live Photos; the video must exist, match its photo's name and be unchanged.
    live = os.path.join(root, "Photos", "Live Photos"); os.makedirs(live)
    lp_photo, lp_video = os.path.join(live, "L (1).HEIC"), os.path.join(live, "L (1).MOV")
    for p, data in ((lp_photo, b"still"), (lp_video, b"motion")):
        open(p, "wb").write(data); os.utime(p, (1667161930, 1667161930))
    db["L1"] = {"uuid": "L1", "filename": "L.HEIC", "size_bytes": 5, "exported": True, "exported_path": lp_photo, "date": date, "kinds": ["live_photo"],
                "sha256": hashlib.sha256(b"still").hexdigest(), "live_video_path": lp_video, "live_video_sha256": hashlib.sha256(b"motion").hexdigest()}
    db["L2"] = {"uuid": "L2", "filename": "M.HEIC", "size_bytes": 5, "exported": True, "exported_path": put("M.HEIC", b"other"), "date": date,
                "kinds": ["live_photo"], "sha256": hashlib.sha256(b"other").hexdigest()}
    ok, problems = pt.check_export(db, library, root)
    by = {(k, os.path.basename(p)) for k, p, _ in problems}
    assert ("missing_live_video", "M.HEIC") in by, problems
    assert not any("L (1)" in p for _, p, _ in problems), problems  # complete pair: no problem, video not an orphan
    assert ok == 3, (ok, problems)  # A.MOV, Película, L (1).HEIC
    open(lp_video, "wb").write(b"changed")
    _, problems = pt.check_export(db, library, root)
    assert ("hash", lp_video) in [(k, p) for k, p, _ in problems], problems
    # RAW+JPEG: the RAW must be there, named like the JPEG, with the size Photos reports.
    jpg, raf = put("R.JPG", b"jpeg"), put("R.DNG", b"rawdata")
    db["R1"] = {"uuid": "R1", "filename": "R.JPG", "size_bytes": 4, "exported": True, "exported_path": jpg, "date": date,
                "sha256": hashlib.sha256(b"jpeg").hexdigest(), "raw_size": 7, "raw_path": raf, "raw_sha256": hashlib.sha256(b"rawdata").hexdigest()}
    db["R2"] = dict(db["R1"], uuid="R2", filename="S.JPG", exported_path=put("S.JPG", b"jpeg2"), sha256=hashlib.sha256(b"jpeg2").hexdigest(), raw_path=None, raw_sha256=None, size_bytes=5)
    _, problems = pt.check_export(db, library, root)
    by = {(k, os.path.basename(p)) for k, p, _ in problems}
    assert ("missing_raw", "S.JPG") in by and not any(n in ("R.JPG", "R.DNG") for _, n in by), problems
    db["R1"]["raw_size"] = 99
    _, problems = pt.check_export(db, library, root, rehash=False)
    assert ("size", raf) in [(k, p) for k, p, _ in problems], problems
    # Replaced with a JPEG-only import: the new item owns the JPEG, the old one only the RAW; nothing is reported.
    db["R1"]["raw_size"] = 7
    db["N1"] = dict(db["R1"], uuid="N1", raw_path=None, raw_sha256=None, raw_size=None, replaces="R1", size_bytes=3, exported_size=4)
    library["N1"] = {"filename": "R.JPG", "size": 3, "date": date, "video": False, "shared": False}  # Photos' rewritten copy
    db["R1"]["replaced_by"] = "N1"
    _, problems = pt.check_export(db, library, root)
    assert not any(n in ("R.JPG", "R.DNG") for _, n in {(k, os.path.basename(p)) for k, p, _ in problems}), problems
    del db["N1"], db["R1"]["replaced_by"], library["N1"]
    del db["R1"], db["R2"]; [os.remove(os.path.join(root, "Videos", n)) for n in ("R.JPG", "R.DNG", "S.JPG")]
    del db["L1"], db["L2"]; os.remove(os.path.join(root, "Videos", "M.HEIC"))
    os.remove(lp_photo); os.remove(lp_video)

    # Two items whose exports have the same SHA-256: reported once, on the second file, naming the first.
    twin = put("A (1).MOV", b"good")
    db["U9"] = dict(db["U1"], uuid="U9", exported_path=twin)
    _, problems = pt.check_export(db, library, root, rehash=False)
    assert [(k, p) for k, p, _ in problems if k == "same_content"] == [("same_content", twin)], problems
    del db["U9"]; os.remove(twin)

    os.chmod(good, 0)  # unreadable file: reported, and the check carries on
    ok, problems = pt.check_export(db, library, root)
    os.chmod(good, 0o644)
    assert ("unreadable", good) in [(k, p) for k, p, _ in problems] and ok == 1, problems
    ok, problems = pt.check_export(db, library, root, rehash=False)
    assert ok == 3 and "hash" not in {k for k, _, _ in problems}, problems
    _, problems = pt.check_export(db, library, root, rehash=False, lang="es")
    assert ("orphan", os.path.join(root, "Videos", "stray.mov"), pt.VERIFY_TEXT["es"]["orphan"]) in problems, problems
    assert set(pt.VERIFY_TEXT["es"]) == set(pt.VERIFY_TEXT["en"]), "every message needs both languages"

# QuickTime mvhd: duration and creation time from a hand-built MOV (v0 and v1), None for anything odd.
import struct
def mov(version, secs, created, pad=0):
    body = (b"\0" + b"\0\0\0") + (struct.pack(">IIII", created, created, 1000, secs * 1000) if version == 0
                                     else struct.pack(">QQIQ", created, created, 1000, secs * 1000))
    body = bytes([version]) + b"\0\0\0" + body[4:]
    mvhd = struct.pack(">I4s", 8 + len(body), b"mvhd") + body
    return struct.pack(">I4s", 20, b"ftyp") + b"qt  " + b"\0" * 8 + struct.pack(">I4s", 8 + len(mvhd), b"moov") + mvhd + b"\0" * pad
with tempfile.TemporaryDirectory() as d:
    f = os.path.join(d, "a.mov")
    open(f, "wb").write(mov(0, 41, 2082844800 + 1_700_000_000))
    assert pt.mov_info(f) == (41.0, 1_700_000_000), pt.mov_info(f)
    open(f, "wb").write(mov(1, 7, 2082844800 + 5))
    assert pt.mov_info(f) == (7.0, 5), pt.mov_info(f)
    open(f, "wb").write(b"not a movie at all")
    assert pt.mov_info(f) == (None, None)
    assert pt.mov_info(os.path.join(d, "missing.mov")) == (None, None)
    open(f, "wb").write(mov(0, 41, 0)[:-10])  # truncated
    assert pt.mov_info(f) == (None, None)

# verify skips items that live on a volume that isn't mounted: not "missing", counted instead.
_db = {"Z": {"uuid": "Z", "filename": "x.jpg", "exported": True, "exported_path": "/Volumes/NoSuchDisk-xyz/Photos/x.jpg", "size_bytes": 1}}
_skipped = {}
_ok, _probs = pt.check_export(_db, {}, "/nonexistent", skipped=_skipped)
assert _probs == [] and _skipped == {"NoSuchDisk-xyz": 1}, (_probs, _skipped)

# compare-folder: one file per group; read-only (the DB file is untouched).
with tempfile.TemporaryDirectory() as d:
    old, ssd, dbp = os.path.join(d, "old"), os.path.join(d, "ssd"), os.path.join(d, "db.json")
    os.makedirs(os.path.join(old, "sub")); os.makedirs(os.path.join(old, ".hidden")); os.makedirs(ssd)
    wr = lambda path, data: open(path, "wb").write(data) and path
    sha = lambda b: hashlib.sha256(b).hexdigest()
    s_main, s_old = wr(os.path.join(ssd, "A.JPG"), b"aaaa"), wr(os.path.join(ssd, "OLD.JPG"), b"oldold")
    s_raw = wr(os.path.join(ssd, "R.DNG"), b"rawraw")
    cdb = {
        "A": {"uuid": "A", "filename": "A.JPG", "exported": True, "exported_path": s_main, "size_bytes": 4, "sha256": sha(b"aaaa")},
        "O": {"uuid": "O", "filename": "OLD.JPG", "exported": True, "exported_path": s_old, "size_bytes": 6},  # pre-v0.14: no sha256
        "R": {"uuid": "R", "filename": "R.JPG", "exported": True, "exported_path": os.path.join(ssd, "R.JPG"), "size_bytes": 9,
              "raw_path": s_raw, "raw_size": 6, "raw_sha256": sha(b"rawraw")},
        "P": {"uuid": "P", "filename": "PENDING.HEIC", "exported": False, "size_bytes": 5},
        "Q": {"uuid": "Q", "filename": "Q.JPG", "exported": False, "size_bytes": 3, "raw_size": 4},
        "D": {"uuid": "D", "filename": "PHOTO1.JPG", "exported": False, "size_bytes": 26},
        "L": {"uuid": "L", "filename": "IMG_0034.HEIC", "exported": False, "size_bytes": 10, "live_video_size": 1000},
        "F": {"uuid": "F", "filename": "FAR.JPG", "exported": False, "size_bytes": 100},
    }
    t0 = 2082844800 + 1_700_000_000
    for n, data in (("diff", mov(0, 41, t0, 100)), ("same", mov(0, 23, t0, 100)), ("bad", b"m" * 480), ("early", mov(0, 23, t0, 100))):
        sp = wr(os.path.join(ssd, n + ".mov"), data)
        cdb[n] = {"uuid": n, "filename": n + ".MOV", "exported": True, "exported_path": sp, "size_bytes": len(data)}
    for n, secs in (("twin_old", 41), ("twin_new", 23)):  # two SSD files share a name; only the second is the real match
        sp = wr(os.path.join(ssd, n, "twin.mov") if os.makedirs(os.path.join(ssd, n)) is None else "", mov(0, secs, t0, 100))
        cdb[n] = {"uuid": n, "filename": "twin.MOV", "exported": True, "exported_path": sp, "size_bytes": os.path.getsize(sp)}
    cdb["ph"] = {"uuid": "ph", "filename": "PH.MOV", "exported": False, "size_bytes": 250, "duration_seconds": 30}
    json.dump(cdb, open(dbp, "w"))
    wr(os.path.join(old, "diff.mov"), mov(0, 12, t0, 110))     # same name, size within 10%, 12 s vs 41 s: another video, nowhere
    wr(os.path.join(old, "same.mov"), mov(0, 23, t0, 105))     # same length and time: stays probably, with the SSD path
    wr(os.path.join(old, "bad.mov"), b"m" * 500)               # metadata unreadable: stays probably
    wr(os.path.join(old, "early.mov"), mov(0, 23, t0 - 3600, 105))  # same length, recorded an hour earlier: nowhere
    wr(os.path.join(old, "twin.mov"), mov(0, 23, t0, 105))
    wr(os.path.join(old, "ph.mov"), mov(0, 12, t0, 200))       # only in Photos: its DB duration (30 s) decides
    wr(os.path.join(old, "copy1.JPG"), b"aaaa")                # same bytes as A.JPG, different name: on_ssd
    wr(os.path.join(old, "sub", "x.jpg"), b"oldold")           # matches the no-hash entry by hashing the SSD copy
    wr(os.path.join(old, "sub", "R.DNG"), b"rawraw")           # RAW companion on the SSD: on_ssd
    wr(os.path.join(old, "pending.heic"), b"12345")            # same name and size as a not-yet-exported item: in_icloud
    wr(os.path.join(old, "Q.DNG"), b"4444")                    # RAW companion of a pending item: in_icloud
    wr(os.path.join(old, "photo1.jpg"), b"x" * 25)              # same name and extension, size within 10%: probably
    wr(os.path.join(old, "IMG_0034.MOV"), b"m" * 500)          # name shared with another file's Live video, other extension: nowhere + note
    wr(os.path.join(old, "far.jpg"), b"f" * 70)                # same name and extension, 30% off: nowhere + note
    wr(os.path.join(old, "other.mp4"), b"zz")                  # nowhere
    wr(os.path.join(old, "gone.jpg"), b"gone")                 # its SSD copy was deleted: must NOT be on_ssd
    cdb["G"] = {"uuid": "G", "filename": "G.JPG", "exported": True, "exported_path": os.path.join(ssd, "G.JPG"), "size_bytes": 4, "sha256": sha(b"gone")}
    locked = os.path.join(old, "locked"); os.makedirs(locked); os.chmod(locked, 0)
    wr(os.path.join(old, "notes.txt"), b"zz")                  # not media: ignored
    wr(os.path.join(old, ".hidden", "h.jpg"), b"zz"); wr(os.path.join(old, "._copy1.JPG"), b"zz"); wr(os.path.join(old, ".h.jpg"), b"zz")
    os.utime(dbp, (1000, 1000))
    before = open(dbp, "rb").read()
    rows = pt.compare_folder(cdb, old, ssd_connected_root=ssd)
    res = {os.path.relpath(p, old): g for g, p, _, _, _ in rows}
    notes = {os.path.relpath(p, old): d for _, p, _, d, _ in rows}
    ssd_paths = {os.path.relpath(p, old): sp for _, p, _, _, sp in rows}
    assert ssd_paths["copy1.JPG"] == s_main and ssd_paths["sub/x.jpg"] == s_old and ssd_paths["other.mp4"] == "", ssd_paths
    assert ssd_paths["same.mov"] == cdb["same"]["exported_path"] and ssd_paths["bad.mov"] == cdb["bad"]["exported_path"] and ssd_paths["ph.mov"] == "", ssd_paths
    assert ssd_paths["diff.mov"] == cdb["diff"]["exported_path"], "the other video's path is given so it can be looked at"
    assert notes["diff.mov"] == pt.VERIFY_TEXT["en"]["other_video_length"].format(a="0:12", b="0:41"), notes
    assert notes["same.mov"].endswith(", 0:23 both") and "recorded" in notes["early.mov"], notes
    assert notes["IMG_0034.MOV"] == notes["far.jpg"] == pt.VERIFY_TEXT["en"]["nowhere_name"], notes
    assert res == {"copy1.JPG": "on_ssd", "sub/x.jpg": "on_ssd", "sub/R.DNG": "on_ssd", "pending.heic": "in_icloud",
                   "Q.DNG": "in_icloud", "photo1.jpg": "probably", "IMG_0034.MOV": "nowhere", "far.jpg": "nowhere", "other.mp4": "nowhere", "gone.jpg": "nowhere", "locked": "nowhere",
                   "diff.mov": "nowhere", "same.mov": "probably", "bad.mov": "probably", "early.mov": "nowhere", "ph.mov": "nowhere", "twin.mov": "probably"}, res
    assert ssd_paths["twin.mov"] == cdb["twin_new"]["exported_path"], ssd_paths
    r = subprocess.run([sys.executable, script, "compare-folder", old, "--root", ssd], env=dict(os.environ, PHOTOS_TRACKER_DB=dbp, PHOTOS_TRACKER_LOG_DIR=d), capture_output=True, text=True)
    assert r.returncode == 0 and r.stdout.count("RESULT\t") == 17 and "RESULT\ton_ssd\t" in r.stdout, (r.stdout, r.stderr)  # --root is honored
    assert open(dbp, "rb").read() == before and os.path.getmtime(dbp) == 1000, "compare-folder must not write the DB"
    os.chmod(locked, 0o755)  # so the temp dir can be removed
    assert set(pt.VERIFY_TEXT["es"]) == set(pt.VERIFY_TEXT["en"])

# SSD trash: only exported items gone from Photos; restore puts files back; purge deletes only inside the trash and drops the item.
with tempfile.TemporaryDirectory() as d:
    db, trash = os.path.join(d, "db.json"), os.path.join(d, "Trash")
    env = dict(os.environ, PHOTOS_TRACKER_DB=db)
    run = lambda *a: subprocess.run([sys.executable, script, *a], env=env, capture_output=True, text=True)
    jpg, raf = os.path.join(d, "D.JPG"), os.path.join(d, "D.DNG")
    open(jpg, "w").write("j"); open(raf, "w").write("r")
    json.dump({"G": {"uuid": "G", "filename": "D.JPG", "exported": True, "exported_path": jpg, "raw_path": raf, "in_library": False},
               "IN": {"uuid": "IN", "filename": "i.jpg", "exported": True, "exported_path": jpg, "in_library": True},
               "RP": {"uuid": "RP", "filename": "r.jpg", "exported": True, "exported_path": jpg, "in_library": False, "replaced_by": "X"},
               "NE": {"uuid": "NE", "filename": "n.mov", "exported": False, "in_library": False}}, open(db, "w"))
    assert run("trash-ssd", "IN", "--trash", trash).returncode != 0, "still in Photos: never trashed"
    assert run("trash-ssd", "RP", "--trash", trash).returncode != 0, "a replaced RAW is the kept backup"
    assert run("forget", "G").returncode != 0, "exported items aren't forgotten"
    r = run("trash-ssd", "G", "--trash", trash); assert r.returncode == 0, r.stderr
    e = json.load(open(db))["G"]
    assert e["trashed_at"] and not os.path.exists(jpg) and not os.path.exists(raf) and all(os.path.exists(t) for _, t in e["trash_files"]), e
    r = run("restore-ssd", "G"); assert r.returncode == 0, r.stderr
    assert os.path.exists(jpg) and os.path.exists(raf) and "trashed_at" not in json.load(open(db))["G"]
    run("trash-ssd", "G", "--trash", trash)
    r = run("purge-trash", "--trash", trash, "--days", "30"); assert r.returncode == 0, r.stderr
    assert "G" in json.load(open(db)), "younger than 30 days: kept"
    r = run("purge-trash", "--trash", trash, "--days", "0"); assert r.returncode == 0, r.stderr
    assert "G" not in json.load(open(db)) and not os.listdir(trash), os.listdir(trash)
    assert run("purge-trash", "--trash", os.path.join(d, "gone"), "--days", "0").returncode != 0, "SSD missing: refuse"
    outside = os.path.join(d, "keep.JPG"); open(outside, "w").write("k")
    db_now = json.load(open(db))
    db_now["OUT"] = {"uuid": "OUT", "filename": "keep.JPG", "exported": True, "in_library": False,
                     "trashed_at": "2000-01-01T00:00:00", "trash_files": [[outside, outside]]}
    json.dump(db_now, open(db, "w"))
    r = run("purge-trash", "--trash", trash, "--days", "0"); assert r.returncode == 0, r.stderr
    assert os.path.exists(outside) and "OUT" in json.load(open(db)), "never delete outside the trash folder"
    db_now = json.load(open(db)); del db_now["OUT"]; json.dump(db_now, open(db, "w"))
    gone = os.path.join(d, "gone.JPG")
    db_now["NF"] = {"uuid": "NF", "filename": "gone.JPG", "exported": True, "exported_path": gone, "in_library": False}
    json.dump(db_now, open(db, "w"))
    assert run("trash-ssd", "NF", "--trash", trash).returncode != 0, "no files on the SSD: refuse"
    del db_now["NF"]; json.dump(db_now, open(db, "w"))
    r = run("forget", "NE"); assert r.returncode == 0, r.stderr
    assert set(json.load(open(db))) == {"IN", "RP"}

# move-folder: rename + rewrite paths (scalars, lists); a sibling sharing the prefix stays; refuse when NEW exists.
with tempfile.TemporaryDirectory() as d:
    old, new = os.path.join(d, "Raw "), os.path.join(d, "JPEG + RAW")
    os.makedirs(old); open(os.path.join(old, "a.DNG"), "w").write("r")
    sib = os.path.join(d, "Raw x", "b.DNG")
    db = os.path.join(d, "db.json")
    json.dump({"M": {"raw_path": old + "/a.DNG", "exported_path": sib, "trash_files": [[old + "/a.DNG", "/t/a.DNG"]], "n": 3}}, open(db, "w"))
    env = dict(os.environ, PHOTOS_TRACKER_DB=db)
    mv = lambda a, b: subprocess.run([sys.executable, script, "move-folder", a, b], env=env, capture_output=True, text=True)
    os.makedirs(os.path.join(d, "taken"))
    r = mv(old, os.path.join(d, "taken")); assert r.returncode != 0 and os.path.isdir(old)
    assert json.load(open(db))["M"]["raw_path"] == old + "/a.DNG", "refusal must change nothing"
    assert mv(old, old + "/in").returncode != 0, "inside itself: refuse"
    r = mv(old, new); assert r.returncode == 0 and "2 paths" in r.stderr, r.stderr
    e = json.load(open(db))["M"]
    assert not os.path.exists(old) and os.path.exists(new + "/a.DNG")
    assert e["raw_path"] == new + "/a.DNG" and e["trash_files"] == [[new + "/a.DNG", "/t/a.DNG"]] and e["exported_path"] == sib and e["n"] == 3, e

# relink: rewrites only real prefix matches (not "Backup2"), renames nothing, refuses nested roots.
with tempfile.TemporaryDirectory() as d:
    db = os.path.join(d, "db.json")
    json.dump({"A": {"exported_path": "/Volumes/Backup/Photos/a.jpg", "raw_path": "/Volumes/Backup2/x", "trash_files": [["/Volumes/Backup/Trash/t", "/z"]]}}, open(db, "w"))
    env = dict(os.environ, PHOTOS_TRACKER_DB=db)
    rl = lambda a, b: subprocess.run([sys.executable, script, "relink", a, b], env=env, capture_output=True, text=True)
    assert rl("/Volumes/Backup", "/Volumes/Backup/in").returncode != 0, "nested: refuse"
    r = rl("/Volumes/Backup/", "/Volumes/Photos"); assert r.returncode == 0 and "2 paths" in r.stderr, r.stderr
    e = json.load(open(db))["A"]
    assert e["exported_path"] == "/Volumes/Photos/Photos/a.jpg" and e["raw_path"] == "/Volumes/Backup2/x", e
    assert e["trash_files"] == [["/Volumes/Photos/Trash/t", "/z"]], e

# purge-trash also clears set-aside copies by day-folder date (no DB record), but never anything outside dated folders.
with tempfile.TemporaryDirectory() as d:
    db, pap = os.path.join(d, "db.json"), os.path.join(d, "Trash")
    env = dict(os.environ, PHOTOS_TRACKER_DB=db)
    json.dump({}, open(db, "w"))
    old_day, today = os.path.join(pap, "2000-01-01"), os.path.join(pap, datetime.date.today().isoformat())
    for folder in (old_day, today): os.makedirs(folder); open(os.path.join(folder, "x.MOV"), "w").write("x")
    open(os.path.join(pap, "keep.txt"), "w").write("k")
    run = lambda *a: subprocess.run([sys.executable, script, *a], env=env, capture_output=True, text=True)
    r = run("purge-trash", "--trash", pap, "--days", "30"); assert r.returncode == 0, r.stderr
    assert not os.path.exists(old_day) and os.path.exists(today + "/x.MOV") and os.path.exists(pap + "/keep.txt")
    r = run("purge-trash", "--trash", pap, "--days", "0"); assert r.returncode == 0, r.stderr
    assert not os.path.exists(today) and os.path.exists(pap + "/keep.txt")

# JSON-only commands must not load AppKit: that is what flashes "Python" in the Dock on every call.
venv_py = os.path.expanduser("~/Library/Application Support/pipx/venvs/osxphotos/bin/python3")
with tempfile.TemporaryDirectory() as d:
    db = os.path.join(d, "db.json")
    json.dump({"U1": {"uuid": "U1", "filename": "a.mov", "exported": False}}, open(db, "w"))
    bf = os.path.join(d, "b.json")
    json.dump([{"uuid": "U1", "path": "/x/a.mov"}], open(bf, "w"))
    code = ("import sys, runpy; sys.argv = ['photos_tracker.py', 'mark-exported-batch', sys.argv[1]]\n"
            "runpy.run_path(%r, run_name='__main__')\n"
            "assert 'AppKit' not in sys.modules, 'AppKit loaded'" % script)
    r = subprocess.run([venv_py if os.path.exists(venv_py) else sys.executable, "-c", code, bf],
                       env=dict(os.environ, PHOTOS_TRACKER_DB=db), capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    assert json.load(open(db))["U1"]["exported"]

# Status lines come out in the app's language; both tables have the same keys.
with tempfile.TemporaryDirectory() as d:
    sdb = os.path.join(d, "db.json")
    json.dump({"U1": {"filename": "a.mov", "exported": False}}, open(sdb, "w"))
    env = dict(os.environ, PHOTOS_TRACKER_DB=sdb)
    run = lambda *a: subprocess.run([sys.executable, script, *a], env=env, capture_output=True, text=True).stderr
    assert "Marked a.mov" in run("mark-exported", "U1", "--path", "/x/a.mov"), "en default"
    assert "marcado como exportado" in run("mark-exported", "U1", "--path", "/x/a.mov", "--lang", "es")
# To Delete album: mark-to-delete flags or re-points; Verify keeps flagged items quiet unless Photos still has them in the album.
with tempfile.TemporaryDirectory() as d:
    db = os.path.join(d, "db.json")
    json.dump({u: {"uuid": u, "filename": u + ".mov", "exported": True, "exported_path": f"/x/{u}.mov"} for u in ("T1", "T2")}, open(db, "w"))
    bf = os.path.join(d, "td.json")
    json.dump([{"uuid": "T1"}, {"uuid": "T2", "path": "/x/T2 (1).mov"}], open(bf, "w"))
    env = dict(os.environ, PHOTOS_TRACKER_DB=db)
    r = subprocess.run([sys.executable, script, "mark-to-delete", bf], env=env, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    d2 = json.load(open(db))
    assert d2["T1"]["to_delete"] and d2["T1"]["to_delete_at"] and d2["T1"]["exported"], d2["T1"]
    assert d2["T2"]["exported_path"] == "/x/T2 (1).mov" and "to_delete" not in d2["T2"], d2["T2"]
    json.dump([{"uuid": "NOPE"}, {"uuid": "T2"}], open(bf, "w"))
    assert subprocess.run([sys.executable, script, "mark-to-delete", bf], env=env, capture_output=True, text=True).returncode != 0
    assert "to_delete" not in json.load(open(db))["T2"], "an unknown uuid must change nothing"
    with tempfile.TemporaryDirectory() as root:
        gone = {"T1": {"uuid": "T1", "filename": "T1.mov", "size_bytes": 4, "exported": True, "to_delete": True,
                       "exported_path": os.path.join(root, "T1.mov")}}
        inlib = lambda albums: {"T1": {"filename": "T1.mov", "size": 4, "video": True, "shared": False, "date": None, "albums": albums}}
        kinds = lambda library: [k for k, _, _ in pt.check_export(gone, library, root)[1]]
        assert kinds(inlib(["Trips", pt.TO_DELETE_ALBUM])) == ["to_delete"]
        assert kinds(inlib(["Trips"])) == ["missing_file"], "taken out of the album: missing again"
        assert kinds({}) == [], "gone from Photos too: quiet"
        gone["T1"].pop("to_delete")
        assert kinds(inlib([pt.TO_DELETE_ALBUM])) == ["missing_file"], "no flag: never quiet"

# sync: a photo in Recently Deleted stays tracked (flagged, not deleted); a Messages photo never saved is flagged too.
import types
def fake(uuid, name, size=50_000_000, syndicated=False, saved=False):
    return types.SimpleNamespace(uuid=uuid, original_filename=name, original_filesize=size, ismovie=False, exif_info=None, date=None,
        incloud=True, albums=[], favorite=False, screenshot=False, shared=False, hidden=False, hasadjustments=False, persons=[],
        uti_original="public.jpeg", israw=False, has_raw=False, syndicated=syndicated, saved_to_library=saved)
opened = []
class FakeDB:
    db_path = "/nonexistent"
    def __init__(self, dbfile=None): opened.append(dbfile)
    def photos(self, intrash=False):
        return [fake("TR", "t.png")] if intrash else [fake("OK", "a.jpg"), fake("SW", "s.jpeg", 0, syndicated=True), fake("SV", "v.jpeg", 0, syndicated=True, saved=True)]
utils = types.SimpleNamespace(get_system_library_path=lambda: "/System/Photos.photoslibrary", get_last_library_path=lambda: None)
sys.modules["osxphotos"] = types.SimpleNamespace(PhotosDB=FakeDB, utils=utils)
sys.modules["osxphotos.utils"] = utils
with tempfile.TemporaryDirectory() as d:
    pt.DB_PATH = os.path.join(d, "db.json")
    json.dump({"TR": {"uuid": "TR", "filename": "t.png", "in_library": True, "exported": False}}, open(pt.DB_PATH, "w"))
    pt.sync(0, 0)
    t = json.load(open(pt.DB_PATH))
    assert t["TR"]["in_library"] and t["TR"]["trashed_in_photos"] and "deleted_at" not in t["TR"], t["TR"]
    assert not t["OK"]["trashed_in_photos"] and not t["OK"]["shared_with_you"]
    assert opened == ["/System/Photos.photoslibrary"], f"scan must open the system library explicitly: {opened}"
    assert t["SW"]["shared_with_you"] and not t["SV"]["shared_with_you"], "saved syndicated photos are normal"

# open_photos_db: no system path -> only the default library as last-opened is accepted; any other library exits.
default_lib = os.path.expanduser("~/Pictures/Photos Library.photoslibrary")
utils.get_system_library_path = lambda: None
utils.get_last_library_path = lambda: default_lib
opened.clear(); pt.open_photos_db()
assert opened == [default_lib], opened
utils.get_last_library_path = lambda: "/Volumes/Other/Other.photoslibrary"
try:
    pt.open_photos_db(); raise AssertionError("must refuse a non-default last library")
except SystemExit as e:
    assert "system Photos library" in str(e.code)

assert set(pt.MSG["es"]) == set(pt.MSG["en"]), "every status line needs both languages"

icloud_after = os.path.getmtime(icloud) if os.path.exists(icloud) else None
assert icloud_before == icloud_after, "a test DB must never be backed up to iCloud"
# The iCloud copy happens only when the app's setting is on.
with tempfile.TemporaryDirectory() as d:
    pt.DB_PATH, pt.ICLOUD_BACKUP_DIR = os.path.join(d, "db.json"), os.path.join(d, "icloud")
    open(pt.DB_PATH, "w").write("{}")
    os.environ.pop("PHOTOS_TRACKER_ICLOUD_BACKUP", None)
    pt.backup_to_icloud(force=True)
    assert not os.path.exists(pt.ICLOUD_BACKUP_DIR), "setting off: no iCloud copy"
    os.environ["PHOTOS_TRACKER_ICLOUD_BACKUP"] = "1"
    pt.backup_to_icloud(force=True)
    assert os.path.exists(os.path.join(pt.ICLOUD_BACKUP_DIR, "heavy_photos_db.json")), "setting on: copy made"
    del os.environ["PHOTOS_TRACKER_ICLOUD_BACKUP"]
# save_db must flush the data to disk before swapping it in.
synced = []
real_fsync = os.fsync
os.fsync = lambda fd: (synced.append(fd), real_fsync(fd))[1]
with tempfile.TemporaryDirectory() as d:
    pt.DB_PATH = os.path.join(d, "db.json")
    pt.save_db({"A": {"uuid": "A"}})
    assert synced, "save_db must fsync before os.replace"
os.fsync = real_fsync

print("ok")

