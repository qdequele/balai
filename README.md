# Range ta chambre

[![Build](https://github.com/qdequele/range-ta-chambre/actions/workflows/build.yml/badge.svg)](https://github.com/qdequele/range-ta-chambre/actions/workflows/build.yml)

"Tidy your room", for a development Mac. A native macOS app and an `rtc` command line tool that:

- find your projects, their git worktrees, branches, and regenerable dependency/build folders (`node_modules`, `target`, `.venv`, ...);
- decide what is finished (merged worktrees and branches, stale folders) and propose cleanups;
- weigh machine-wide caches (npm, pnpm, Cargo, pip, Xcode, Homebrew, Docker, ...);
- watch running coding agents (Claude Code, Codex, Gemini CLI, ...) with their memory and CPU;
- suggest settings that keep agents from filling the disk (shared Cargo target, sccache, Time Machine exclusions, ...);
- ship an MCP server, so agents can check the machine before heavy work and clean up after themselves.

## Build and install

```sh
scripts/bundle.sh            # builds build/Range ta chambre.app (ad-hoc signed)
scripts/bundle.sh --install  # same, then copies it to /Applications
```

The bundle contains both the app and the CLI (`Contents/MacOS/rtc`). The app's Optimizations screen can
symlink the CLI into `~/.local/bin/rtc`.

`RTC_ARCHS="arm64 x86_64" scripts/bundle.sh` builds a universal app (one build per architecture, joined with
`lipo`; works with the Command Line Tools). `RTC_VERSION` and `RTC_BUILD` set the bundle version and build number.

### Prebuilt downloads

Every push to `main` and every pull request builds a universal app on GitHub Actions
([workflow](.github/workflows/build.yml)): open a run under
[Actions](https://github.com/qdequele/range-ta-chambre/actions/workflows/build.yml) and download the
`Range-ta-chambre-macos-universal` (app, zipped) or `rtc-macos-universal` (CLI alone) artifact. Pushing a `v*` tag
also publishes both files on a GitHub release, with the bundle version taken from the tag.

The app is only ad-hoc signed, so macOS quarantines a downloaded copy and Gatekeeper refuses to open it
("cannot be opened" or "is damaged"). After unzipping, either right-click the app and choose Open (then confirm), or
remove the quarantine attribute:

```sh
xattr -dr com.apple.quarantine "Range ta chambre.app"
xattr -d com.apple.quarantine rtc   # for the standalone CLI
```

Proper distribution, where it opens without that step, needs a paid Apple Developer ID Application certificate and
notarization. That is not implemented. It would take these repository secrets: the certificate exported as a base64
`.p12` and its password (e.g. `MACOS_CERTIFICATE`, `MACOS_CERTIFICATE_PASSWORD`), the signing identity name, and
notarization credentials (`APPLE_ID`, `APPLE_TEAM_ID` and an app-specific password, or an App Store Connect API key),
then `codesign --options runtime --timestamp` with that identity, `xcrun notarytool submit --wait` and
`xcrun stapler staple` in the workflow.

For development: `swift build`, `swift run RangeTaChambre`, `swift run rtc -- <command>`, and
`swift run rtc-tests` for the self-checks. Debug launch arguments for screenshots:
`open -n "build/Range ta chambre.app" --args --section overview|tidy|projects|caches|agents|tips --appearance light|dark --window-size 900x560`.
Sections are switched from the toolbar's segmented control or with ⌘1…⌘6; the scan status is in the bottom bar.

## Updates and releases

The app updates itself with [Sparkle 2](https://sparkle-project.org). The app is only ad-hoc signed, so what
proves an update is genuine is Sparkle's EdDSA signature: each release zip is signed in CI with a private key only
you hold, and the app checks it against the public key built into it (`SUPublicEDKey`). It checks
`https://github.com/qdequele/range-ta-chambre/releases/latest/download/appcast.xml` once a day (Settings > Updates,
or Range ta chambre > Check for Updates…), and an update waits until any clean or automatic tidy pass is over.

Keep the app in `/Applications` (`scripts/bundle.sh --install`, or move the downloaded app there before opening
it). Sparkle replaces the app in place, so the `~/.local/bin/rtc` symlink and the MCP registration, which both
point inside the bundle, keep working across updates. A quarantined app opened straight from Downloads runs from a
temporary copy; the app then refuses to link the CLI or register the MCP server until it is moved.

Builds without a public key (local builds, and CI builds before the setup below) have the updater switched off:
the menu item is greyed out and Settings says why.

### One-time setup (you, once)

```sh
# 1. Sparkle's tools, same version as Package.swift
curl -fsSLO https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz
mkdir sparkle && tar -xf Sparkle-2.10.1.tar.xz -C sparkle

# 2. Create the key pair. The private key stays in your login keychain; this prints the public key.
./sparkle/bin/generate_keys

# 3. Commit the public key (it is public), from the repository root
./sparkle/bin/generate_keys -p > sparkle-public-key.txt
git add sparkle-public-key.txt && git commit -m "Add the Sparkle public key" && git push

# 4. Give the private key to CI as a secret, then delete the exported copy
./sparkle/bin/generate_keys -x sparkle-private.key
gh secret set SPARKLE_PRIVATE_KEY --repo qdequele/range-ta-chambre < sparkle-private.key
rm -P sparkle-private.key
```

Keep a backup of the private key (`generate_keys -x <file>` to a safe place, such as a password manager).

### Cutting a release

```sh
git tag v0.2.0 && git push origin v0.2.0
```

The tag build:
- refuses to continue without `sparkle-public-key.txt` and the `SPARKLE_PRIVATE_KEY` secret;
- bundles the app with `CFBundleShortVersionString` from the tag and `CFBundleVersion` = the run number, which always
  increases and is what Sparkle compares;
- signs the zip with `sign_update`, verifies the signature, writes `appcast.xml`;
- publishes a GitHub release with the app zip, the CLI tarball and `appcast.xml`.

Copies of the app that were built before the public key existed cannot update themselves: install the first
signed release by hand once.

### If the private key is lost

Nobody can sign updates that existing installs will accept, and installs keep running their version. Create a new
key pair (steps 2 to 4), release with the new public key, and ask users to download that release by hand once; from
then on updates work again. If the key leaks, do the same immediately: anyone with it could ship an "update" that
installed copies would trust.

## CLI

```
rtc scan [--no-gh] [--json]   Find projects, worktrees and regenerable folders
rtc todo [--rescan] [--json]  What can be tidied up, with ids
rtc clean [--all] [--deps] [--yes]
                              Clean the safe candidates; --all adds the ones to review,
                              --deps adds every other dependency/build folder (--worktree-deps is an alias)
rtc auto [--dry-run] [--force] Keep the obvious things tidy (only when autoTidy is on, or --force)
rtc undo [--list] [<id>]      Recreate branches deleted by rtc or the app, from the journal
rtc backup [exclude|include]  Git projects that could be cloned back, and Time Machine exclusions
rtc caches                    Machine-wide caches (package managers, Docker, agents...)
rtc caches clean <id> [--yes] Clean one cache; Docker images: two confirmations around the exact list
                              (non-interactive: --yes --yes-really)
rtc status [--json]           Disk, memory, load, running coding agents, limits
rtc tips [apply <id>]         Optimizations for machines running coding agents
rtc mcp                       Run the MCP server on stdio
rtc config                    Show the configuration file
```

`rtc clean` always rescans first and asks for confirmation unless `--yes` is given.

## MCP server

Register it with Claude Code (user scope):

```sh
claude mcp add --scope user range-ta-chambre -- "/Applications/Range ta chambre.app/Contents/MacOS/rtc" mcp
```

Use the path of your `rtc` binary. The Optimizations screen can register it for you. Tools:

| Tool | What it does |
| --- | --- |
| `dev_env_status` | Free disk, memory pressure, CPU load, running agent sessions, heaviest processes, and `warnings` when a limit from the config is exceeded |
| `list_projects` | Projects with their size, regenerable folders and worktrees |
| `cleanup_candidates` | What can be tidied, each with an `id` and a `confidence`: `safe`, `review`, or `dependencies` (folders inside a worktree that is kept) |
| `list_caches` | Machine-wide caches with their size and safety |
| `clean` | Cleans candidates or caches by id. Dry run by default (`dry_run: true`); agents are told to ask the user before passing `false` |
| `optimization_tips` | Machine-level settings and whether each is applied |

## Safety rules

- Merged does not mean finished. A worktree or branch is `done` (and its branch deletable) only with both
  - a proof of merge: a merged pull request containing the local tip, or an ancestry merge into the default branch with commits of its own, and
  - a proof of abandonment: the remote branch is gone (`[gone]` upstream).

  Merged with the remote still there, never pushed, or never used (no commits of its own) is `review`: the worktree folder
  may be offered, the branch is kept.
- Always `active`, whatever the merge state: activity in the last 48 hours (commit, index, HEAD or reflog of the worktree),
  a running process whose working directory is inside the worktree, a branch checked out anywhere (main checkout included).
- Worktrees are never force-removed: `git worktree remove` without `--force`, so git refuses when anything is uncommitted.
  Branches are deleted with `git branch -d`; `-D` only with the merged-pull-request proof (squash merges).
- Nothing but stale build and dependency folders is preselected in the app; worktrees and branches are always opt-in, and the
  confirmation counts folders, worktrees and branches separately.
- Every worktree removal and branch deletion is journaled first (with the tip commit) in
  `~/Library/Logs/range-ta-chambre/actions.jsonl`, whether it comes from the app, `rtc` or the MCP `clean` tool.
  `rtc undo` or "Recently deleted" in the app recreate deleted branches (refusing a name that exists).
- Only known regenerable folder names are deleted, only inside your home directory and never a top-level folder.
  `target`, `.venv`, `build`, `Pods`, ... need their marker file (`Cargo.toml`, `pyvenv.cfg`, ...).
  Ambiguous names (`dist`, `build`, `out`, `coverage`, `.cache`, ...) are only deleted when git ignores them.
  Extra Cargo target directories (`target-*` next to `Cargo.toml`, with Cargo's `CACHEDIR.TAG`) count as `target`, and a
  tree is always reported once, at its highest regenerable level. Also covered: `.next`, `.turbo`, `.vite`, `.swc`,
  `.astro`, `.docusaurus`, `.pnpm-store`, `test-results`, `playwright-report`, ... Folders holding local state
  (`.vercel`, `.wrangler`, `.terraform`) and single files (`.eslintcache`, `*.tsbuildinfo`) are not touched.
- Stale projects' folders are proposed (and preselected) in "Safe to clean". Every other dependency and build folder,
  in main checkouts and worktrees alike, is listed under "Dependencies and build folders": never preselected, with
  filters by kind and by folder age, and "select all shown" skips folders of a checkout where a process is running
  ("in use"). Deleting them keeps the checkout, its branch and its uncommitted work.
- Caches are cleaned with their own tool when there is one (`npm cache clean`, `brew cleanup`, ...). Docker volumes are never touched.
  "Older Docker builds" removes images superseded by a newer build of the same Compose service, plus untagged leftovers of rebuilds,
  without `--force`. It keeps the newest build of each service, every image a container uses, and all pulled images.
  Removing images ("Docker images": every image no container uses; "Older Docker builds") takes two confirmations:
  the second is a sheet listing the exact images (name, size, age, total), fetched at that moment, and nothing can be
  removed if Docker cannot be queried. Exactly the listed images still eligible are removed, never a blanket prune.
  MCP `clean` refuses these two ids with `dry_run=false` unless `confirm_images: true`; the dry run returns the list.
- Optimizations edit one config file each, only when you click, and back it up next to it as `<file>.rtc-backup`
  (`~/.cargo/config.toml`, `~/.claude/settings.json`). Time Machine exclusions set the same sticky attribute `tmutil addexclusion` sets.

## Whole projects and Time Machine

A git project whose work is all on its remote can be cloned again, so backing it up mostly costs time and space. Each
scan checks every git project, read-only:

- a remote exists;
- uncommitted files (main checkout and worktrees inside the project folder);
- local branches and detached worktrees with commits no remote has (unpushed, or never pushed);
- stashes;
- git-ignored files that are not build or dependency folders and look precious: `.env*`, `*.db`, `*.sqlite*`, `*.pem`,
  `*.key`, `*.p12`, `secrets*` (ignored folders are looked into, bounded).

Each project is `recoverable` (remote, and nothing above), `partly` (remote, but something only lives here; the reasons
are listed) or `local-only` (no remote). Excluding a whole project drops all of its local-only work from backups, so:

- Optimizations > "Keep clonable projects out of Time Machine" opens a list where only `recoverable` projects are
  preselected; `partly` ones can be ticked one by one (their reasons in orange, plus a confirmation); `local-only` ones
  are never offered. The saved size is the project minus folders already excluded.
- The Projects detail header shows whether the project is backed up, with an Exclude / Include toggle.
- When an excluded project later gains local-only work, À ranger says so at the top, with "Include again".
- Every change is journaled in `actions.jsonl` and can be undone (Include again, `rtc backup include`). Automatic
  tidying never touches project-level exclusions. The exclusion is the same sticky attribute `tmutil addexclusion` sets.

```sh
rtc backup [--json]                     # classification, reasons, exclusion state
rtc backup exclude <path>... [--force]  # --force needed for projects with local-only work; never without a remote
rtc backup include <path>...
```

MCP `list_projects` reports each project's classification, local-only work and exclusion state; no MCP tool changes
exclusions.

## Automatic tidying

Off by default. Switch it on in Settings > "Keep it tidy automatically" (or `"autoTidy": true`). While the app runs it
checks every 15 minutes and runs at the chosen interval (default 24 h); `rtc auto` does the same from a terminal, and the
Optimizations screen can install a LaunchAgent running `rtc auto` daily. It only takes what is obvious:

- build and dependency folders of projects and worktrees idle for the stale delay;
- leftover git metadata of worktrees whose folder is already gone;
- worktrees and their branches that are `done` (see the rules above) with no activity for 7 days;
- Docker untagged images and build cache older than 7 days (`docker image prune -f`, `docker builder prune -f --filter until=168h`).

Never anything to review, dependencies of worktrees in use, slow-to-rebuild caches, package manager stores, Docker volumes,
containers or tagged images. "Preview now" in Settings and `rtc auto --dry-run` show the plan; MCP `cleanup_candidates` marks
those items `auto_tidy: true`. Each run is journaled and shown under "Recently deleted"; categories can be switched off one by one.

## Configuration

`~/.config/range-ta-chambre/config.json` (edited from the app's Settings, or by hand):

```json
{
  "maxAgentSessions" : 4,
  "maxLoadPerCore" : 1.5,
  "minFreeDiskGB" : 20,
  "roots" : [ "~/Projects" ],
  "staleDays" : 30,
  "useGitHub" : true,
  "autoTidy" : false,
  "autoTidyIntervalHours" : 24,
  "autoTidyArtifacts" : true,
  "autoTidyWorktrees" : true,
  "autoTidyDocker" : true
}
```

`useGitHub` runs `gh pr list` in GitHub repositories to detect squash-merged pull requests.
The last scan is cached in `~/Library/Caches/range-ta-chambre/last-scan.json`.

## Building with the Command Line Tools only

The project builds without Xcode, which imposes a few constraints:

- No Swift Testing or XCTest: the self-checks are the `rtc-tests` executable (`swift run rtc-tests`), which uses
  `@testable import RTCCore` and so only builds in debug. `scripts/bundle.sh` builds the `rtc` and `RangeTaChambre`
  products in release, never `rtc-tests`.
- The SDK's macro plugins ship with Xcode only. A bare `@State` is a macro there, so the app uses
  `typealias LocalState = SwiftUI.State` and `@LocalState` everywhere. Do not use `@State`, `@Observable`, `#Preview`
  or other macros. `@Published`, `@StateObject`, `@EnvironmentObject`, `@AppStorage` and `@Environment` work.
- The bundle is ad-hoc signed (`codesign --sign -`), so macOS may ask for confirmation on first launch.
