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

## CLI

```
rtc scan [--no-gh] [--json]   Find projects, worktrees and regenerable folders
rtc todo [--rescan] [--json]  What can be tidied up, with ids
rtc clean [--all] [--worktree-deps] [--yes]
                              Clean the safe candidates; --all adds the ones to review,
                              --worktree-deps adds dependency/build folders of worktrees you keep
rtc auto [--dry-run] [--force] Keep the obvious things tidy (only when autoTidy is on, or --force)
rtc undo [--list] [<id>]      Recreate branches deleted by rtc or the app, from the journal
rtc caches                    Machine-wide caches (package managers, Docker, agents...)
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
- Deleting a worktree's dependencies keeps the worktree, its branch and its uncommitted work.
- Caches are cleaned with their own tool when there is one (`npm cache clean`, `brew cleanup`, ...). Docker volumes are never touched.
  "Older Docker builds" removes images superseded by a newer build of the same Compose service, plus untagged leftovers of rebuilds,
  without `--force`. It keeps the newest build of each service, every image a container uses, and all pulled images.
- Optimizations edit one config file each, only when you click, and back it up next to it as `<file>.rtc-backup`
  (`~/.cargo/config.toml`, `~/.claude/settings.json`). Time Machine exclusions set the same sticky attribute `tmutil addexclusion` sets.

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
