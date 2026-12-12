#!/bin/bash
# Developer ID release: archive -> export -> notarize -> staple -> signed DMG -> checksum. Steps in docs/RELEASE.md.
# usage: TEAM_ID=XXXXXXXXXX NOTARY_PROFILE=<keychain profile> scripts/release.sh [--dry-run]
#   TEAM_ID         10-character Apple Developer team ID (developer.apple.com > Membership)
#   NOTARY_PROFILE  name given to `xcrun notarytool store-credentials` (credentials stay in the login keychain, never here)
#   --dry-run       prints every step and runs nothing; the two variables may be unset
# Output: build/release/SpareRoll-<version>.dmg and .dmg.sha256. Never installs anything and never touches the installed app.
set -euo pipefail
cd "$(dirname "$0")/.."

dry=0
[ "${1:-}" = "--dry-run" ] && dry=1
[ $# -le 1 ] && { [ $# -eq 0 ] || [ $dry = 1 ]; } || { echo "usage: scripts/release.sh [--dry-run]" >&2; exit 2; }

fail() { echo "error: $*" >&2; exit 1; }
step() { echo; echo "==> $*"; }
# Prints the command; runs it unless --dry-run.
run() { printf '    $'; printf ' %q' "$@"; echo; [ $dry = 1 ] || "$@"; }

TEAM_ID=${TEAM_ID:-}
NOTARY_PROFILE=${NOTARY_PROFILE:-}
if [ $dry = 1 ]; then
  TEAM_ID=${TEAM_ID:-<TEAM_ID>}
  NOTARY_PROFILE=${NOTARY_PROFILE:-<NOTARY_PROFILE>}
else
  [ -n "$TEAM_ID" ] || fail "TEAM_ID is not set (your 10-character Apple team ID, developer.apple.com > Membership)."
  [ -n "$NOTARY_PROFILE" ] || fail "NOTARY_PROFILE is not set. Create one with: xcrun notarytool store-credentials <name> (docs/RELEASE.md, step 2)."
fi

# Names and version come from project.yml, so the bundle ID and product name can change without touching this script.
project=$(awk '/^name:/ {print $2; exit}' project.yml)
version=$(awk -F'"' '/CFBundleShortVersionString/ {print $2; exit}' project.yml)
[ -n "$project" ] && [ -n "$version" ] || fail "cannot read name or CFBundleShortVersionString from project.yml"
out=build/release
archive=$out/$project.xcarchive
exportdir=$out/export
plist=$out/ExportOptions.plist
identity="Developer ID Application"

if [ $dry = 0 ]; then
  step "Pre-flight"
  [ -z "$(git status --porcelain)" ] || fail "the working tree has uncommitted changes; release from a clean main."
  [ "$(git rev-parse --abbrev-ref HEAD)" = main ] || fail "not on main."
  security find-identity -v -p codesigning | grep -q "$identity.*($TEAM_ID)" \
    || fail "no \"$identity\" certificate for team $TEAM_ID in the keychain (docs/RELEASE.md, step 1)."
  xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 \
    || fail "notarytool cannot use the keychain profile \"$NOTARY_PROFILE\" (docs/RELEASE.md, step 2)."
fi

step "Archive Release ($project $version), Developer ID signed with the hardened runtime"
run rm -rf "$out"
run mkdir -p "$out"
run xcodegen generate -q
# Overrides on the command line beat project.yml, so the everyday build keeps its Apple Development signing.
run xcodebuild archive -project "$project.xcodeproj" -scheme "$project" -configuration Release -archivePath "$archive" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" DEVELOPMENT_TEAM="$TEAM_ID" \
  ENABLE_HARDENED_RUNTIME=YES CODE_SIGN_ENTITLEMENTS=Config/DeveloperID.entitlements OTHER_CODE_SIGN_FLAGS=--timestamp

step "Export with Developer ID signing"
if [ $dry = 1 ]; then echo "    (writes $plist: method developer-id, team $TEAM_ID)"; else
  cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>$identity</string>
</dict></plist>
EOF
fi
run xcodebuild -exportArchive -archivePath "$archive" -exportPath "$exportdir" -exportOptionsPlist "$plist"
if [ $dry = 1 ]; then app="$exportdir/<App>.app"; else
  app=$(find "$exportdir" -maxdepth 1 -name '*.app' | head -1)
  [ -n "$app" ] || fail "export produced no .app in $exportdir"
fi
name=$(basename "$app" .app | tr ' ' '-')
# The product keeps its internal name; only the shipped DMG is branded.
dmg=$out/SpareRoll-$version.dmg
zip=$out/$name-notarize.zip

step "Check the signature"
run codesign --verify --deep --strict --verbose=2 "$app"

step "Notarize the app (waits for Apple's answer, usually a few minutes)"
run ditto -c -k --keepParent "$app" "$zip"
run xcrun notarytool submit "$zip" --keychain-profile "$NOTARY_PROFILE" --wait
run xcrun stapler staple "$app"
run xcrun stapler validate "$app"
run spctl --assess --type execute --verbose "$app"

step "Build, sign, notarize and staple the DMG"
stage=$out/dmg
run rm -rf "$stage"
run mkdir -p "$stage"
run ditto "$app" "$stage/Spare Roll.app"
run codesign --verify --deep --strict --verbose=2 "$stage/Spare Roll.app"
run spctl --assess --type execute --verbose "$stage/Spare Roll.app"
run ln -s /Applications "$stage/Applications"
run hdiutil create -volname "Spare Roll" -srcfolder "$stage" -ov -format UDZO "$dmg"
run codesign --sign "$identity" --timestamp "$dmg"
run xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
run xcrun stapler staple "$dmg"
run xcrun stapler validate "$dmg"

step "Checksum"
if [ $dry = 1 ]; then echo "    \$ shasum -a 256 $dmg > $dmg.sha256"; else
  (cd "$out" && shasum -a 256 "$(basename "$dmg")" > "$(basename "$dmg").sha256" && cat "$(basename "$dmg").sha256")
fi

step "Done: $dmg"
[ $dry = 1 ] && echo "(dry run: nothing was built, signed or submitted)"
exit 0
