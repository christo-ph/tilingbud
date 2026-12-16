# Releasing TilingBud

A release is a version tag on `main`. The workflow `.github/workflows/release.yml` builds it, signs it with Developer
ID, notarizes app and DMG, publishes a GitHub release with the DMG, the zip for updates and the Sparkle appcast, and
updates the Homebrew cask.

## Version numbers

- `x.y.z` (SemVer). Patch (`1.1.1`) for fixes and for a new macOS build that needs a change; minor (`1.2.0`) for
  features; major only for a break users notice.
- The version comes from the tag; the build number is `major × 10000 + minor × 100 + patch` (`1.1.0` is 10100).

## Release notes

- Every change a user can notice adds one line in plain words to `docs/releases/unreleased.md`, at the latest when the
  change is finished.
- For a release, the lines of `unreleased.md` become `docs/releases/<version>.md`: a first sentence that says what the
  release is about, then up to about eight bullets, English, no internals. `unreleased.md` starts again with its header.
- The workflow refuses a tag without `docs/releases/<version>.md`. It puts the notes and "Tested on: …" into the GitHub
  release and the update feed, so TilingBud's update dialog shows them. The website's "What's new" page reads the same
  files.

## Steps

1. `main` is green: build without new warnings, all unit tests, `just analyze`, `just private-api`, `just behaviors`.
2. `docs/releases/<version>.md` written and `unreleased.md` emptied (see above).
3. A full `just live` of this version on real hardware (not a virtual machine), every test green or skipped with a
   reason, recorded as a row in "Release runs" of `docs/macos-compatibility.md` with the result `passed`. A test that
   failed in the full run counts when its failure is understood and it passes when run again on its own
   (`just live <NAME>`). The workflow refuses a version without such a row.
4. Commit and push, then tag the commit on `main` and push only that tag: `git tag 1.1.0 && git push origin 1.1.0`.
5. On GitHub the job "Sign, notarize and publish" waits in the environment `release-signing`: approve it.
6. Check the release page, the DMG and that an installed older version offers the update.

## Rules

- A pushed version tag is never moved, deleted or rewritten, also not by rewriting history: pushing it again starts the
  release workflow anew. A mistake after a release is fixed in the next patch version.
- A release run that was started by accident is cancelled on GitHub (Actions > Release > Cancel workflow run), never
  approved.
