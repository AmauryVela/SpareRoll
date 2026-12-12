#!/bin/bash
# Developer ID release: archive -> export -> notarize -> staple -> signed DMG -> checksum. Steps in docs/RELEASE.md.
# usage: TEAM_ID=XXXXXXXXXX NOTARY_PROFILE=<keychain profile> scripts/release.sh [--dry-run]
#   TEAM_ID         10-character Apple Developer team ID (developer.apple.com > Membership)
#   NOTARY_PROFILE  name given to `xcrun notarytool store-credentials` (credentials stay in the login keychain, never here)
#   --dry-run       prints every step and runs nothing; the two variables may be unset
# Output: build/release/SpareRoll-<version>.dmg, .dmg.sha256 and appcast.xml (Sparkle; upload it as a release asset next to the DMG). Never installs anything and never touches the installed app.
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
build_number=$(awk -F'"' '/CFBundleVersion/ {print $2; exit}' project.yml)
[ -n "$build_number" ] || fail "cannot read CFBundleVersion from project.yml"
repo_url=https://github.com/AmauryVela/SpareRoll

if [ $dry = 0 ]; then
  step "Pre-flight"
  ! grep -q 'SUPublicEDKey: REPLACE_WITH' project.yml || fail "SUPublicEDKey in project.yml is still the placeholder; generate the Sparkle key pair first (docs/RELEASE.md, step 5)."
  sign_update=$(find ~/Library/Developer/Xcode/DerivedData -path '*artifacts/sparkle/Sparkle/bin/sign_update' 2>/dev/null | head -1)
  [ -n "$sign_update" ] || fail "Sparkle's sign_update not found; resolve packages first (xcodegen generate && xcodebuild -resolvePackageDependencies -project $project.xcodeproj -scheme $project)."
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
run ditto "$app" "$stage/$(basename "$app")"
run codesign --verify --deep --strict --verbose=2 "$stage/$(basename "$app")"
run spctl --assess --type execute --verbose "$stage/$(basename "$app")"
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

step "Sparkle appcast (EdDSA signature from the login keychain)"
if [ $dry = 1 ]; then echo "    \$ sign_update $dmg   ->   $out/appcast.xml"; else
  sig=$("$sign_update" "$dmg")  # prints: sparkle:edSignature="..." length="..."
  [ -n "$sig" ] || fail "sign_update produced nothing; is the Sparkle private key in the login keychain? (docs/RELEASE.md, step 5)"
  cat > "$out/appcast.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Spare Roll</title>
    <item>
      <title>Version $version</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$build_number</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
      <enclosure url="$repo_url/releases/download/v$version/$(basename "$dmg")" type="application/octet-stream" $sig/>
    </item>
  </channel>
</rss>
EOF
  echo "    wrote $out/appcast.xml"
fi

step "Done: $dmg"
[ $dry = 1 ] && echo "(dry run: nothing was built, signed or submitted)"
exit 0
