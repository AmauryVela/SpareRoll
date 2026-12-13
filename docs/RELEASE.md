# Releasing Spare Roll

Step by step for the maintainer. Two channels: **A. Developer ID download** (first, notarized DMG from the website) and **B. Mac App Store** (in parallel, once the PhotoKit build is feature-complete). Keep certificates, passwords and the App Store Connect login out of the repo: you run the "one-time" steps, and `scripts/release.sh` does the rest from your keychain.

## One-time setup

### 1. Developer ID Application certificate (channel A)
1. Xcode > Settings > Accounts > select your team > Manage Certificates > `+` > **Developer ID Application**. (Needs the Account Holder or Admin role.)
2. Check it is in your login keychain: `security find-identity -v -p codesigning | grep "Developer ID Application"`. It ends with your team ID in parentheses.
3. Your team ID is the 10-character code in that line (also at developer.apple.com > Membership). It is `TEAM_ID` below.

### 2. Notarization credentials (channel A)
1. At appleid.apple.com > Sign-In and Security > App-Specific Passwords, create one named "notarytool".
2. Store it in your keychain (the script only ever sees the profile name):
   ```
   xcrun notarytool store-credentials spareroll-notary --apple-id <your Apple ID> --team-id <TEAM_ID>
   ```
   It asks for the app-specific password. Type it there; do not put it in a file or share it.
3. Check: `xcrun notarytool history --keychain-profile spareroll-notary`.

### 3. App Store Connect record (channel B)
1. developer.apple.com > Certificates, Identifiers & Profiles > Identifiers > `+` > App IDs > App: bundle ID `com.amauryvela.SpareRoll` (the same as `PRODUCT_BUNDLE_IDENTIFIER` in `project.yml`). Capabilities: App Sandbox is implied; no others.
2. Certificates: create **Apple Distribution** and **Mac Installer Distribution** (or let Xcode manage signing when you archive).
3. Profiles: a **Mac App Store Connect** provisioning profile for that bundle ID (automatic signing in Xcode creates it).
4. appstoreconnect.apple.com > Apps > `+` > New App: platform macOS, name "Spare Roll: Photo Backup", primary language English (U.S.), the bundle ID above, SKU `spare-roll-mac`, full access.
5. Price: Free. Availability: all regions you want.

### 5. Sparkle update key (channel A)
Auto-updates are signed with an EdDSA key pair. The private key lives only in your login keychain; nothing is written to a file.
1. Resolve packages once so Sparkle's tools exist: `xcodegen generate && xcodebuild -resolvePackageDependencies -project SpareRoll.xcodeproj -scheme SpareRoll`.
2. Run:
   ```
   "$(find ~/Library/Developer/Xcode/DerivedData -path '*artifacts/sparkle/Sparkle/bin/generate_keys' | head -1)"
   ```
   (the tool sits under `DerivedData/SpareRoll-*/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys`). It creates the key in the login keychain (allow the prompt) and prints the **public key**, a base64 string. Running it again only reprints it.
3. Set `SUPublicEDKey` in `project.yml` (replacing `REPLACE_WITH_SPARKLE_PUBLIC_KEY`). Until then `scripts/release.sh` refuses to run. The private key stays in the keychain; back it up with `generate_keys -x <file>` only to a safe place outside the repo, since losing it means installed copies can never update.

### 4. Website live (both channels)
Follow the Publish steps in the site repo's README. The privacy and support URLs must open before you submit to the App Store; the DMG link goes on the landing page.

## Release the Developer ID download (channel A)

1. Everything merged to `main`, version bumped (see Versioning in `.github/CONTRIBUTING.md`), `scripts/lint.sh` and `scripts/test.sh` green.
2. Build from the public tree only, never from the development checkout: the DMG must be built from the exact source the public repo shows. Merge the release changes into public `main` first (it only takes pull requests), then work in a clean, up-to-date `main` checkout. Run `xcodegen generate` and `xcodebuild -resolvePackageDependencies -project SpareRoll.xcodeproj -scheme SpareRoll` there once, so Sparkle and its signing tools resolve in that tree too. See the plan first, from that checkout:
   ```
   TEAM_ID=<TEAM_ID> NOTARY_PROFILE=spareroll-notary scripts/release.sh --dry-run
   ```
3. Run it (about 10 to 20 minutes, most of it waiting for Apple twice):
   ```
   TEAM_ID=<TEAM_ID> NOTARY_PROFILE=spareroll-notary scripts/release.sh
   ```
   It archives with the hardened runtime and `Config/DeveloperID.entitlements`, exports with Developer ID, notarizes and staples the app, builds the DMG, signs, notarizes and staples the DMG, and writes `build/release/SpareRoll-<version>.dmg` plus `.dmg.sha256` (volume and app inside the DMG are named "Spare Roll"). If notarization is rejected, get the log: `xcrun notarytool log <submission id> --keychain-profile spareroll-notary`.
4. Test the DMG on a Mac that has never run the app, or at least from the Downloads folder (quarantined): `spctl -a -vv -t install <dmg>` should say "accepted, source=Notarized Developer ID". Open it, drag the app, launch. Do not test over the installed app while an export runs (see the safety rules in `.github/CONTRIBUTING.md`).
5. Publish: tag `v<version>` on the merged squash commit of public `main` (push the tag), create a GitHub Release with the DMG in this repo's Releases and link it from the landing page. Upload the DMG and its `.sha256`, and put this line in the release notes: `shasum -a 256 -c SpareRoll-X.Y.dmg.sha256` (run it in the folder with both files).
6. Sparkle: the script also signs the DMG (`sign_update`, key from the login keychain) and writes `build/release/appcast.xml`. Upload **both** `SpareRoll-<version>.dmg` and `appcast.xml` as assets of the GitHub Release `v<version>`; the app reads `releases/latest/download/appcast.xml`, so the newest release must carry the appcast. The App Store build contains no Sparkle.

Hardened-runtime note: the app now needs `photos-library` and `apple-events` entitlements to keep working once the hardened runtime is on. They are in `Config/DeveloperID.entitlements`. First real run: check Photos access and "Replace with JPEG" (Automation prompt) in the notarized build, because this has not been run yet.

## Release to the Mac App Store (channel B)

Only once the sandboxed build no longer depends on the Python scripts (at minimum the PhotoKit scan and the backup-folder bookmark).

1. In Xcode, select the scheme, set the configuration for Archive to `Release-AppStore` (Edit Scheme > Archive), set automatic signing with your team, Product > Archive.
2. Organizer > Distribute App > App Store Connect > Upload. Fix any validation message (privacy manifest, encryption flag, icon sizes).
3. **TestFlight for Mac:** in App Store Connect > TestFlight, the build appears after processing (minutes). Add yourself as an internal tester, install from the TestFlight app on a Mac, and run a real backup of a small test library. Internal testing needs no review. External testers need Beta App Review.
4. Listing: fill English (U.S.) and Spanish (Mexico) from `docs/store/listing.md`: name, subtitle, promotional text, description, keywords, URLs, category Photography (secondary Utilities), age rating 4+, App Privacy "Data Not Collected", review notes, screenshots (light and dark).
5. Select the build, answer export compliance (no non-exempt encryption), and Submit for Review. Choose manual release the first time so you can time it with the website.

## Every release checklist

- [ ] `scripts/lint.sh` (includes `scripts/check-strings.sh`: every string has Spanish, no stale keys) and `scripts/test.sh`.
- [ ] CHANGELOG entry and version bump on main.
- [ ] Both configurations still compile: normal Release, and `Release-AppStore` (`xcodebuild -configuration Release-AppStore`).
- [ ] No secrets in the repo (`.gitignore` blocks `*.p8 *.p12 *.cer .env`).
- [ ] Website text still matches the shipping build (README "Verify before going live").
