#!/bin/bash
# Wrapper for photos_tracker.py. Python comes from, in order: $PHOTOS_TRACKER_PYTHON, the pipx osxphotos venv
# under $HOME, then python3 on the PATH. Only `sync` needs osxphotos; every other command is plain Python.
PY="${PHOTOS_TRACKER_PYTHON:-}"
if [ -z "$PY" ]; then
  for c in "$HOME/Library/Application Support/pipx/venvs/osxphotos/bin/python3" "$HOME/.local/pipx/venvs/osxphotos/bin/python3"; do
    [ -x "$c" ] && PY="$c" && break
  done
fi
PY="${PY:-python3}"
if [ "$1" = sync ] && ! "$PY" -c "import osxphotos" 2>/dev/null; then
  echo "osxphotos is not installed for $PY. Install it with: pipx install osxphotos (or set PHOTOS_TRACKER_PYTHON to a python that has it)." >&2
  exit 1
fi
exec "$PY" "$(dirname "$0")/photos_tracker.py" "$@"
