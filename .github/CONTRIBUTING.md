# Contributing to Spare Roll

Works the same whether you write the code yourself or use any AI coding tool.

1. Open an issue first for anything bigger than a small fix.
2. Branch from `main`: `feature/<short-slug>`.
3. Run `scripts/lint.sh` and `scripts/test.sh` before pushing; both must pass.
4. One logical change per commit, with one plain line saying what changed for the user.
5. Open a pull request using the template. Keep it small and focused; no new dependencies without discussion. Say what you ran and what you did not check.
6. User-visible strings go in `Sources/Localizable.xcstrings` (English and Spanish).

## Versioning
The maintainer bumps `CFBundleShortVersionString` and `CFBundleVersion` in `project.yml` in a direct commit on `main` and tags `vX.Y`. Contributors do not bump versions.

## Safety rules
- Never commit real photo libraries, databases, logs or personal paths. Tests must use throwaway data and never touch the real database or Keychain.
- Export never merges, dedupes, overwrites or deletes: every Photos item gets its own file. The app removes nothing from Photos on its own: only Replace with JPEG and Delete from Photos move items to Recently Deleted, and macOS asks first.
- Don't quit or relaunch the app while an export is running when you test a local build.
- Don't force-push `main`.
- Screenshots in a PR show only the Spare Roll window.

How the app works inside: [docs/ARCHITECTURE.md](/docs/ARCHITECTURE.md).
