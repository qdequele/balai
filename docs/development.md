# Development

## Layout

| Path | What |
| --- | --- |
| `Sources/RTCCore` | Everything that scans, decides and deletes: shared by the app, the CLI and the MCP server. |
| `Sources/RangeTaChambre` | The SwiftUI app. |
| `Sources/rtc` | The `rtc` command line tool (includes `rtc mcp`). |
| `Sources/rtc-tests` | Self-checks (an executable, see below). |
| `scripts/bundle.sh` | Builds and ad-hoc signs `build/Range ta chambre.app`. |
| `scripts/make-dmg.sh` | Disk image (app + Applications link) with `hdiutil`, verified mounted read-only. |
| `scripts/make-icon.swift`, `scripts/make-appcast.sh` | App icon, Sparkle appcast for releases. |
| `scripts/changelog.sh` | Next version from the "Unreleased" entries, stamping a release, release notes. |

## Build and test

```sh
swift build                    # debug build of everything
swift run rtc-tests            # self-checks
swift run rtc -- status        # the CLI
swift run RangeTaChambre       # the app, without a bundle (updates off)
scripts/bundle.sh              # build/Range ta chambre.app, this Mac's architecture
scripts/bundle.sh --install    # same, then copies it to /Applications
scripts/bundle.sh --dmg        # same, plus build/Range-ta-chambre-<version>.dmg (scripts/make-dmg.sh)
```

`scripts/bundle.sh` takes these environment variables:

| Variable | Effect |
| --- | --- |
| `RTC_ARCHS="arm64 x86_64"` | Universal app: one build per architecture (separate scratch paths), joined with `lipo`. |
| `RTC_VERSION`, `RTC_BUILD` | `CFBundleShortVersionString` and `CFBundleVersion` (CI passes the tag and the run number). |
| `RTC_SPARKLE_PUBLIC_KEY` | Sparkle public key; defaults to `sparkle-public-key.txt`. Without one the updater is off. |
| `RTC_NO_UPDATES=1` | Updater off even when a key exists (local testing). |

The self-checks create throwaway git repositories and folders under `~/Library/Caches/range-ta-chambre/` and use a
temporary journal; they never touch your projects. They need `git`, and use `-c user.name/-c user.email` for commits,
so no git identity is required.

## Command Line Tools only

The project builds without Xcode, which imposes a few constraints:

- **No Swift Testing or XCTest.** The self-checks are the `rtc-tests` executable, which uses `@testable import RTCCore`
  and therefore only builds in debug. `scripts/bundle.sh` builds the `rtc` and `RangeTaChambre` products in release,
  never `rtc-tests`.
- **No macros.** The SDK's macro plugins ship with Xcode only, and a bare `@State` is a macro there. The app uses
  `typealias LocalState = SwiftUI.State` and `@LocalState` everywhere. Do not use `@State`, `@Observable`, `#Preview`
  or other macros. `@Published`, `@StateObject`, `@EnvironmentObject`, `@AppStorage` and `@Environment` work.
- **Ad-hoc signature.** The bundle is signed with `codesign --sign -`, so a downloaded copy is quarantined (see the
  README) and macOS may ask for confirmation on first launch.

CI builds on GitHub's `macos-26` image (full Xcode), so code must also compile with that SDK; guard newer APIs with
`#available`.

## Launch arguments

| Argument | Effect |
| --- | --- |
| `--section overview\|tidy\|projects\|caches\|agents\|tips` | Open on that section. |
| `--appearance light\|dark` | Force the appearance. |
| `--window-size 1280x800` | Resize the main window. |
| `--demo` (or `RTC_DEMO=1`) | A fictional machine for screenshots and demos: invented projects under `/Users/demo`, fixed stats, caches, agents and journal. Nothing is read from or written to the disk, Docker or the network, and every action is refused with a notice. |

Screenshots in `docs/screenshots/` are made with:

```sh
RTC_NO_UPDATES=1 scripts/bundle.sh
"build/Range ta chambre.app/Contents/MacOS/RangeTaChambre" --demo --section tidy --appearance light --window-size 1280x800
# then: screencapture -o -l<window id> docs/screenshots/tidy.png
```

## Releases and updates

The app updates itself with [Sparkle 2](https://sparkle-project.org). Since the app is only ad-hoc signed, what proves
an update is genuine is Sparkle's EdDSA signature: CI signs each release zip with a private key only the maintainer
holds, and the app checks it against the public key built into it.

### One-time key setup

```sh
curl -fsSLO https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz
mkdir sparkle && tar -xf Sparkle-2.10.1.tar.xz -C sparkle
./sparkle/bin/generate_keys                                 # private key goes to the login keychain
./sparkle/bin/generate_keys -p > sparkle-public-key.txt     # commit this file
./sparkle/bin/generate_keys -x sparkle-private.key
gh secret set SPARKLE_PRIVATE_KEY --repo qdequele/range-ta-chambre < sparkle-private.key
rm -P sparkle-private.key                                   # keep a backup somewhere safe first
```

### Releases are automatic

Every push to `main` whose `CHANGELOG.md` has entries under "Unreleased" is released by CI, in the same run that
builds it:

1. **Version.** `scripts/changelog.sh next` picks it from the entries: a minor bump when there is an `Added`,
   `Changed`, `Removed` or `Deprecated` section, a patch bump otherwise (only `Fixed` or `Security`).
2. **Build**, with that version, signed for Sparkle.
3. **Stamp and tag.** The "Unreleased" entries move under `## [X.Y.Z] - <date>`, CI commits that to `main` as
   "Release vX.Y.Z" and tags it `vX.Y.Z`. That push starts no new run.
4. **Publish** the GitHub release; installed apps then update themselves.

So to ship a change, add its entry under "Unreleased" in the pull request and merge. A merge without entries
(documentation, CI, dependency updates) releases nothing. Several merges in a row are released one after the other;
when `main` has moved on before a run reaches step 3, that run stops there and the run for the newest commit releases
everything. If publishing fails after the tag was pushed, re-run the failed job: it carries on from the tag.

To choose the version yourself (a major version, say), do step 3 by hand, which releases the same way:

```sh
scripts/changelog.sh stamp X.Y.Z && git commit -m "Release vX.Y.Z" CHANGELOG.md
git tag vX.Y.Z && git push origin main vX.Y.Z
```

The release build refuses to run without `sparkle-public-key.txt` and the `SPARKLE_PRIVATE_KEY` secret. It bundles a
universal app (short version from the plan, build number from the run number, which is what Sparkle compares), signs
and verifies the zip, writes `appcast.xml`, and publishes a GitHub release with the disk image, the app zip, the CLI
tarball, `appcast.xml` and `SHA256SUMS.txt`. Sparkle updates from the zip; the disk image is for first installs. The
disk image has no arranged window: laying out icons needs Finder automation, which does not run headlessly on CI. The release notes are the CHANGELOG section for that version.

If the private key is lost, no update that existing installs accept can be signed: make a new key pair, release with
the new public key, and ask users to install that release by hand once. If it leaks, do the same immediately.

### Developer ID signing (not implemented)

Opening without the Gatekeeper step needs an Apple Developer ID Application certificate and notarization. It would take
repository secrets for the certificate (`.p12` as base64 and its password), the signing identity, and notarization
credentials (Apple ID, team ID and an app-specific password, or an App Store Connect API key), then
`codesign --options runtime --timestamp`, `xcrun notarytool submit --wait` and `xcrun stapler staple` in the workflow.
