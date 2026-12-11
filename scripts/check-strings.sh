#!/bin/bash
# Fails when a string catalog key has no Spanish text, has Spanish that drops or adds a %-placeholder, or is stale
# (Xcode marks keys the code no longer uses; delete them). Covers Localizable.xcstrings and InfoPlist.xcstrings.
# usage: scripts/check-strings.sh [catalog...]   scripts/check-strings.sh --self-test
cd "$(dirname "$0")/.." || exit 1
exec python3 - "$@" <<'PY'
import json, re, sys

PH = re.compile(r"%(?:\d+\$)?[-+0# ]*\d*(?:\.\d+)?(?:ll|l|h)?[@dfsuxXic]")

def holes(text):
    """Placeholder types without their position ("%1$lld" and "%lld" are the same hole), sorted."""
    return sorted(re.sub(r"\d+\$", "", m) for m in PH.findall(text.replace("%%", "")))

def leaves(unit):
    """Every text of a localization: its plain value, or each plural/device variation value."""
    if "stringUnit" in unit:
        yield "", unit["stringUnit"].get("value", "")
    for kind, cases in unit.get("variations", {}).items():
        for case, sub in cases.items():
            for name, text in leaves(sub):
                yield f"{kind}.{case}{('.' + name) if name else ''}", text

def check(path):
    problems = []
    for key, entry in json.load(open(path))["strings"].items():
        if entry.get("extractionState") == "stale":
            problems.append(f"{path}: stale key (no longer in the code, delete it): {key!r}")
            continue
        if entry.get("shouldTranslate") is False:
            continue
        es = entry.get("localizations", {}).get("es")
        texts = list(leaves(es)) if es else []
        if not texts or any(not t.strip() for _, t in texts):
            problems.append(f"{path}: missing Spanish: {key!r}")
            continue
        # The key is the English text unless an English variant says otherwise; compare placeholder counts only.
        want = holes(key)
        for name, t in texts:
            # "%#@name@" hands the number to a plural variation; those texts are checked as variations.
            if want and "%#@" not in t and holes(t) != want and "." not in name:
                problems.append(f"{path}: Spanish placeholders differ from the key {key!r}: {t!r}")
    return problems

if sys.argv[1:] == ["--self-test"]:
    import os, tempfile
    d = tempfile.mkdtemp()
    ok = {"strings": {"Hi": {"localizations": {"es": {"stringUnit": {"value": "Hola"}}}}}}
    bad = {"strings": {"Hi": {}, "Old": {"extractionState": "stale"}, "N %lld": {"localizations": {"es": {"stringUnit": {"value": "N"}}}}}}
    for name, data in (("ok", ok), ("bad", bad)):
        json.dump(data, open(os.path.join(d, name), "w"))
    assert check(os.path.join(d, "ok")) == []
    assert len(check(os.path.join(d, "bad"))) == 3
    print("check-strings self-test passed")
    sys.exit(0)

problems = [p for c in sys.argv[1:] or ["Sources/Localizable.xcstrings", "Sources/InfoPlist.xcstrings"] for p in check(c)]
if problems: print("\n".join(problems))
sys.exit(1 if problems else 0)
PY
