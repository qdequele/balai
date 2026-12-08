# Development

## Layout

| Path | What |
| --- | --- |
| `Sources/BalaiCore` | Everything that scans, decides and deletes: shared by the app, the CLI and the MCP server. |
| `Sources/BalaiApp` | The SwiftUI app. |
| `Sources/balai` | The `balai` command line tool (includes `balai mcp`). |
| `Sources/balai-tests` | Self-checks (an executable, see below). |
| `scripts/bundle.sh` | Builds and signs `build/Balai.app` (ad hoc, or with `BALAI_SIGN_IDENTITY`). |
| `scripts/notarize.sh` | Has Apple notarize an app or disk image and staples the ticket. |
| `scripts/make-dmg.sh` | Disk image (app + Applications link) with `hdiutil`, verified mounted read-only. |
| `scripts/make-icon.swift`, `scripts/make-appcast.sh` | App icon, Sparkle appcast for releases. |
| `scripts/changelog.sh` | Next version from the "Unreleased" entries, stamping a release, release notes. |

## Build and test

```sh
swift build                    # debug build of everything
swift run balai-tests            # self-checks
swift run balai -- status        # the CLI
swift run BalaiApp       # the app, without a bundle (updates off)
scripts/bundle.sh              # build/Balai.app, this Mac's architecture
scripts/bundle.sh --install    # same, then copies it to /Applications
scripts/bundle.sh --dmg        # same, plus build/Balai-<version>.dmg (scripts/make-dmg.sh)
```

`scripts/bundle.sh` takes these environment variables:

| Variable | Effect |
| --- | --- |
| `BALAI_ARCHS="arm64 x86_64"` | Universal app: one build per architecture (separate scratch paths), joined with `lipo`. |
| `BALAI_VERSION`, `BALAI_BUILD` | `CFBundleShortVersionString` and `CFBundleVersion` (CI passes the tag and the run number). |
| `BALAI_SPARKLE_PUBLIC_KEY` | Sparkle public key; defaults to `sparkle-public-key.txt`. Without one the updater is off. |
| `BALAI_NO_UPDATES=1` | Updater off even when a key exists (local testing). |
| `BALAI_SIGN_IDENTITY` | Code signing identity (name or SHA-1 from `security find-identity -v -p codesigning`). Default: ad hoc. Also read by `scripts/make-dmg.sh`. |

The self-checks create throwaway git repositories and folders under `~/Library/Caches/balai/` and use a
temporary journal; they never touch your projects. They need `git`, and use `-c user.name/-c user.email` for commits,
so no git identity is required.

## Command Line Tools only

The project builds without Xcode, which imposes a few constraints:

- **No Swift Testing or XCTest.** The self-checks are the `balai-tests` executable, which uses `@testable import BalaiCore`
  and therefore only builds in debug. `scripts/bundle.sh` builds the `balai` and `BalaiApp` products in release,
  never `balai-tests`.
- **No macros.** The SDK's macro plugins ship with Xcode only, and a bare `@State` is a macro there. The app uses
  `typealias LocalState = SwiftUI.State` and `@LocalState` everywhere. Do not use `@State`, `@Observable`, `#Preview`
  or other macros. `@Published`, `@StateObject`, `@EnvironmentObject`, `@AppStorage` and `@Environment` work.
- **Ad-hoc signature by default.** Without `BALAI_SIGN_IDENTITY` the bundle is signed with `codesign --sign -`, which
  needs no certificate and is fine on the Mac that built it. Releases are signed with a Developer ID and notarized
  (see below).

CI builds on GitHub's `macos-26` image (full Xcode), so code must also compile with that SDK; guard newer APIs with
`#available`.

## Launch arguments

| Argument | Effect |
| --- | --- |
| `--section overview\|tidy\|projects\|caches\|agents\|tips` | Open on that section. |
| `--project <name>` | Select that project in the Projects table. |
| `--appearance light\|dark` | Force the appearance. |
| `--window-size 1280x800` | Resize the main window. |
| `--snapshot file.png` | Save the main window at the screen's full resolution (2x on Retina), then quit. The app draws its own window, so no Screen Recording permission is needed. |
| `--demo` (or `BALAI_DEMO=1`) | A fictional machine for screenshots and demos: invented projects under `/Users/demo`, fixed stats, caches, agents and journal. Nothing is read from or written to the disk, Docker or the network, and every action is refused with a notice. |

Screenshots in `docs/screenshots/` are made with:

```sh
BALAI_NO_UPDATES=1 scripts/bundle.sh
open -n build/Balai.app --args --demo --section tidy --appearance light --window-size 1280x800 \
  --snapshot "$PWD/docs/screenshots/tidy.png"
# If no window shows (a window closed in a previous run stays closed), `open build/Balai.app` brings it back.
```

## Releases and updates

The app updates itself with [Sparkle 2](https://sparkle-project.org). What proves an update is genuine is Sparkle's
EdDSA signature, whatever the code signature (which is how ad-hoc signed installs move to Developer ID builds): CI signs each release zip with a private key only the maintainer
holds, and the app checks it against the public key built into it.

### One-time key setup

```sh
curl -fsSLO https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz
mkdir sparkle && tar -xf Sparkle-2.10.1.tar.xz -C sparkle
./sparkle/bin/generate_keys                                 # private key goes to the login keychain
./sparkle/bin/generate_keys -p > sparkle-public-key.txt     # commit this file
./sparkle/bin/generate_keys -x sparkle-private.key
gh secret set SPARKLE_PRIVATE_KEY --repo qdequele/balai < sparkle-private.key
rm -P sparkle-private.key                                   # keep a backup somewhere safe first
```

### Releases are automatic

Every push to `main` whose `CHANGELOG.md` has entries under "Unreleased" is released by CI, in the same run that
builds it:

1. **Version.** `scripts/changelog.sh next` picks it from the entries: a minor bump when there is an `Added`,
   `Changed`, `Removed` or `Deprecated` section, a patch bump otherwise (only `Fixed` or `Security`).
2. **Build**, with that version, signed for Sparkle.
3. **Stamp and tag.** The "Unreleased" entries move under `## [X.Y.Z] - <date>`, CI commits that to `main` as
   "Release vX.Y.Z" and tags it `vX.Y.Z`. That push starts no new run. `main` only takes commits whose build
   passed (see [Rules on `main`](#rules-on-main)), so the run first marks this commit as built: it is the commit it
   built plus the stamped changelog.
4. **Publish** the GitHub release; installed apps then update themselves.

So to ship a change, add its entry under "Unreleased" in the pull request and merge. A merge without entries
(documentation, CI, dependency updates) releases nothing. Several merges in a row are released one after the other;
when `main` has moved on before a run reaches step 3, that run stops there and the run for the newest commit releases
everything. If publishing fails after the tag was pushed, re-run the failed job: it carries on from the tag.

To choose the version yourself (a major version, say), do step 3 by hand. Stamp the changelog in a pull request,
which releases nothing when merged since "Unreleased" is then empty:

```sh
scripts/changelog.sh stamp X.Y.Z && git commit -m "Release vX.Y.Z" CHANGELOG.md
```

Then tag the merged commit, which releases the same way:

```sh
git fetch origin main && git tag vX.Y.Z origin/main && git push origin vX.Y.Z
```

The release build refuses to run without `sparkle-public-key.txt` and the `SPARKLE_PRIVATE_KEY` secret. It bundles a
universal app (short version from the plan, build number from the run number, which is what Sparkle compares), signs
and verifies the zip, writes `appcast.xml`, and publishes a GitHub release with the disk image, the app zip, the CLI
tarball, `appcast.xml` and `SHA256SUMS.txt`. Sparkle updates from the zip; the disk image is for first installs. The
disk image has no arranged window: laying out icons needs Finder automation, which does not run headlessly on CI. The release notes are the CHANGELOG section for that version.

If the private key is lost, no update that existing installs accept can be signed: make a new key pair, release with
the new public key, and ask users to install that release by hand once. If it leaks, do the same immediately.

### Rules on `main`

A ruleset on the repository ("main: build must pass") only lets a commit onto `main` once the "Build the Mac app"
check has passed on it. That is what makes auto-merge wait for CI on a pull request, and it also refuses a direct
push of a commit that was never built. Nobody is exempt, and GitHub does not let a ruleset exempt GitHub Actions,
which is why the release job vouches for its changelog commit (step 3 above). The ruleset names the check: if the
build job is renamed in `build.yml`, rename it in the ruleset and in `REQUIRED_CHECK` too.

### Developer ID signing and notarization

Release builds are signed with a "Developer ID Application" certificate and the hardened runtime, then the app and the
disk image are notarized and stapled (`scripts/notarize.sh`), so Gatekeeper opens them without a warning. A release
refuses to build without the five secrets below. Builds of `main` that release nothing are signed when the
certificate is there but not notarized; pull requests never see the secrets and are signed ad hoc.

| Secret | What |
| --- | --- |
| `DEVELOPER_ID_CERTIFICATE_P12` | The certificate and its private key, exported as `.p12`, in base64. |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | The password chosen at export. |
| `APPLE_API_KEY_P8` | An App Store Connect API key (the contents of the `.p8` file), used only to notarize. |
| `APPLE_API_KEY_ID`, `APPLE_API_ISSUER_ID` | That key's ID and the issuer ID shown above the list of keys. |

One-time setup, with a paid Apple Developer account (only the Account Holder can create this certificate):

1. **Certificate.** In Keychain Access: Certificate Assistant > Request a Certificate From a Certificate Authority,
   "Saved to disk". At <https://developer.apple.com/account/resources/certificates/add> choose "Developer ID
   Application", upload the request, download the `.cer` and open it. With Xcode: Settings > Accounts > Manage
   Certificates > + > Developer ID Application does the same.
2. **Export.** In Keychain Access > My Certificates, right-click "Developer ID Application: ..." > Export, as `.p12`,
   with a password.
3. **API key.** At <https://appstoreconnect.apple.com/access/integrations/api>, create a key with the "Developer"
   role and download the `.p8` (offered once).
4. **Secrets.**

   ```sh
   base64 -i DeveloperID.p12 | gh secret set DEVELOPER_ID_CERTIFICATE_P12
   gh secret set DEVELOPER_ID_CERTIFICATE_PASSWORD        # asks for the value
   gh secret set APPLE_API_KEY_P8 < AuthKey_XXXXXXXXXX.p8
   gh secret set APPLE_API_KEY_ID
   gh secret set APPLE_API_ISSUER_ID
   ```

   Then delete the `.p12` and move the `.p8` somewhere safe.

The certificate is valid for five years; apps signed and notarized before it expires keep working. To do a signed,
notarized build locally:

```sh
xcrun notarytool store-credentials balai-notary --key AuthKey_XXXXXXXXXX.p8 --key-id XXXXXXXXXX --issuer <issuer id>
export BALAI_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=balai-notary
scripts/bundle.sh && scripts/notarize.sh "build/Balai.app"
scripts/make-dmg.sh && scripts/notarize.sh build/Balai-*.dmg
```
