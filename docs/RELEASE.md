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
1. developer.apple.com > Certificates, Identifiers & Profiles > Identifiers > `+` > App IDs > App: bundle ID `com.amauryvela.SpareRoll` (use whatever `PRODUCT_BUNDLE_IDENTIFIER` says in `project.yml`). Capabilities: App Sandbox is implied; no others.
2. Certificates: create **Apple Distribution** and **Mac Installer Distribution** (or let Xcode manage signing when you archive).
3. Profiles: a **Mac App Store Connect** provisioning profile for that bundle ID (automatic signing in Xcode creates it).
4. appstoreconnect.apple.com > Apps > `+` > New App: platform macOS, name "Spare Roll: Photo Backup", primary language English (U.S.), the bundle ID above, SKU `spare-roll-mac`, full access.
5. Price: Free. Availability: all regions you want.

### 4. Website live (both channels)
Follow the Publish steps in the site repo's README. The privacy and support URLs must open before you submit to the App Store; the DMG link goes on the landing page.

## Release the Developer ID download (channel A)

1. Everything merged to `main`, version bumped (see Versioning in `.github/CONTRIBUTING.md`), `scripts/lint.sh` and `scripts/test.sh` green.
2. See the plan first:
   ```
   TEAM_ID=<TEAM_ID> NOTARY_PROFILE=spareroll-notary scripts/release.sh --dry-run
   ```
3. Run it (about 10 to 20 minutes, most of it waiting for Apple twice):
   ```
   TEAM_ID=<TEAM_ID> NOTARY_PROFILE=spareroll-notary scripts/release.sh
   ```
   It archives with the hardened runtime and `Config/DeveloperID.entitlements`, exports with Developer ID, notarizes and staples the app, builds the DMG, signs, notarizes and staples the DMG, and writes `build/release/SpareRoll-<version>.dmg` plus `.dmg.sha256` (volume and app inside the DMG are named "Spare Roll"). If notarization is rejected, get the log: `xcrun notarytool log <submission id> --keychain-profile spareroll-notary`.
4. Test the DMG on a Mac that has never run the app, or at least from the Downloads folder (quarantined): `spctl -a -vv -t install <dmg>` should say "accepted, source=Notarized Developer ID". Open it, drag the app, launch. Do not test over the installed app while an export runs (see the safety rules in `.github/CONTRIBUTING.md`).
5. Publish: tag `vX.Y`, create a GitHub Release with the DMG in this repo's Releases and link it from the landing page. Paste the checksum in the release notes.
6. If Sparkle is adopted later: add the appcast step.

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
