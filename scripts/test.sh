#!/bin/bash
# Generate the project and run the unit tests; prints failures and the totals only.
# A full run outlasts a tool timeout (several minutes): start it in the background and wait for the totals.
# Extra arguments go to xcodebuild (CI passes signing overrides).
cd "$(dirname "$0")/.." || exit 1
mkdir -p build
xcodegen generate -q || exit 1
xcodebuild test -project PhotosTracker.xcodeproj -scheme PhotosTracker -derivedDataPath build \
  -testLanguage en -testRegion US "$@" > build/test.log 2>&1
status=$?
grep -E "error:|: failed|\*\* TEST" build/test.log | sort -u
grep "Executed [0-9]* tests" build/test.log | tail -1
exit $status
