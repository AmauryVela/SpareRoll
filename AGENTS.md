# AGENTS.md

Instructions for AI coding assistants (and humans) working on Spare Roll. Human-oriented rules also live in `.github/CONTRIBUTING.md`.

## What this is
Spare Roll is a macOS app (SwiftUI) that backs up your Photos library to a disk, network share or folder, so you can later free space in Photos and iCloud. Every Photos item becomes its own file on the destination, and a JSON database records what was exported.

## Layout
- `Sources/`: the SwiftUI app, plus `Localizable.xcstrings` (all UI text).
- `Tests/`: XCTest unit tests.
- `scripts/`: Python scripts bundled into the app as resources (`photos_tracker.py` and helpers), plus `lint.sh` and `test.sh`.
- `tools/`: Python self-checks for the bundled scripts. Not part of the app.
- `Config/`, `project.yml`: build settings. The Xcode project is generated and not committed.
- `docs/ARCHITECTURE.md`: how the pieces fit (database, export, verify, Replace flow). Read it before changing core behavior.

## Build and test
```
xcodegen generate          # creates SpareRoll.xcodeproj from project.yml
xcodebuild build -project SpareRoll.xcodeproj -scheme SpareRoll \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=
scripts/lint.sh            # Swift format, Python syntax, string catalogs
scripts/test.sh            # unit tests (pass the same signing flags without a certificate)
```
A full test run takes minutes; run it in the background and read the totals. Run both scripts before opening a pull request.

## Hard rules
1. **Tests use throwaway data.** Never touch a real database, the Keychain, a real backup folder or the real Photos library from a test or a script run.
2. **Export is "as is".** Each Photos item gets its own file. Never merge, dedupe or overwrite files. Deleting an exported file is only allowed through an existing, user-confirmed flow.
3. **Never delete from Photos**, except through the existing, user-confirmed Replace flow.
4. **Do not quit or relaunch the app while an export is running** when you test locally; wait for it to finish or pause it.
5. **Strings:** every user-visible string goes in `Sources/Localizable.xcstrings` with English and Spanish. Code, comments and keys are English.
6. **Accessibility:** controls need VoiceOver labels, and status is never conveyed by color alone (add text or an icon).
7. **Keep changes small and focused.** One logical change per pull request; no drive-by refactors.
8. **No new dependencies** without discussing it in an issue first.
9. No personal paths, library contents, names or credentials in code, tests, fixtures or screenshots.

## Commits and pull requests
- Branch from `main`: `feature/<short-slug>`.
- One commit per logical change, with a single plain line saying what changed for the user (for example "Sidebar: collapsible sections").
- Fill in `.github/pull_request_template.md`: what changed, Validation, Decisions, Not checked.
- Add one small test for new logic (a branch, a parser, a data write, a bug fix).
