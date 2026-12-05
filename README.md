# Range ta chambre

[![Build](https://github.com/qdequele/range-ta-chambre/actions/workflows/build.yml/badge.svg)](https://github.com/qdequele/range-ta-chambre/actions/workflows/build.yml)
[![Latest release](https://img.shields.io/github/v/release/qdequele/range-ta-chambre)](https://github.com/qdequele/range-ta-chambre/releases/latest)

**A Mac app that tidies up after coding agents: finished git worktrees, merged branches, forgotten `node_modules` and
`target` folders, bloated caches.**

*Range ta chambre* is French for "tidy your room", what every parent says. The app finds what is finished on your
development Mac, proves it is safe to remove, and asks before touching anything. It ships with an `rtc` command line
tool and an MCP server, so coding agents can check the machine and clean up after themselves.

![À ranger: what can be tidied, with merged worktrees, stale folders and a recently deleted branch](docs/screenshots/tidy.png)

| Overview | Coding agents | Dark mode |
| --- | --- | --- |
| ![Overview](docs/screenshots/overview.png) | ![Agents](docs/screenshots/agents.png) | ![Overview in dark mode](docs/screenshots/overview-dark.png) |

*Screenshots use the built-in demo data (`--demo`): every project, path and session in them is invented.*

## What it does

- **Finds your projects** (git or not), their worktrees and branches, and their regenerable folders: `node_modules`,
  `.next`, `target`, `.venv`, `dist`, `DerivedData`, ...
- **Decides what is finished**, with proof: a worktree is "done" only when its work is merged *and* its remote branch
  is gone, and never while something runs in it or it was touched in the last 48 hours.
- **Cleans on request**: worktrees and branches you tick, build folders of idle projects, any other dependency folder
  you pick, machine-wide caches (npm, pnpm, Cargo, uv, Xcode, Homebrew, Docker, ...).
- **Watches coding agents**: every Claude Code, Codex or Gemini CLI session with its folder, memory and CPU, and
  warnings when disk, memory or load cross your limits.
- **Suggests settings** that stop agents from filling the disk: a shared Cargo target directory, sccache, Time Machine
  exclusions for build folders and for projects that can be cloned again.
- **Can keep things tidy on its own**, opt-in and limited to what is obvious.
- **Remembers what it deleted**: every branch deletion is journaled and can be undone.
- **Keeps count**: how much it has tidied so far, with steps to reach: 1 GB, 10 GB, 100 GB, 1 TB...

## Install

**Download** the `.dmg` from the [latest release](https://github.com/qdequele/range-ta-chambre/releases/latest),
open it and drag *Range ta chambre* onto *Applications* (the app updates itself only from `/Applications`).
macOS 14 or later, Apple silicon or Intel.

The disk image and the app are ad-hoc signed, not notarized, so Gatekeeper blocks the first launch. Either
right-click the app in Applications, choose Open and confirm, or remove the quarantine flag from the copied app:

```sh
xattr -dr com.apple.quarantine "/Applications/Range ta chambre.app"
```

After that the app updates itself (Sparkle, with signed updates). Notarizing the app would remove this step; it needs
an Apple Developer ID, which the project does not have yet. The same app also comes zipped
(`Range-ta-chambre-macos-universal.zip`), and `rtc-macos-universal.tar.gz` is the CLI alone.

**Build from source** with Xcode or just the Command Line Tools:

```sh
git clone https://github.com/qdequele/range-ta-chambre.git && cd range-ta-chambre
scripts/bundle.sh --install    # builds, signs ad hoc and copies the app to /Applications
scripts/bundle.sh --dmg        # or: also builds build/Range-ta-chambre-<version>.dmg
```

## Quick start

### The app

Open it and it scans `~/Projects`, `~/Developer`, `~/Code` and similar folders (change them in Settings). Then:

- **Overview**: disk, memory, CPU, agents, how much was tidied so far, and what your projects weigh.
- **À ranger** ("to tidy"): what can go, in three groups: *Safe to clean*, *Worth a look*, and the opt-in
  *Dependencies and build folders*. Only build folders of idle projects are preselected; you tick the rest.
- **Projects**: every project with its folders, worktrees and branches, one by one.
- **Caches**, **Agents**, **Tips**: machine-wide caches, running agent sessions, and settings worth applying.

Nothing is deleted without a confirmation that says exactly what will go.

### The `rtc` CLI

The CLI ships inside the app (Tips > "Install the `rtc` command" links it into `~/.local/bin`).

```sh
rtc status                 # disk, memory, load, agent sessions, warnings, total tidied so far
rtc todo                   # what can be tidied, with ids (from the last scan)
rtc clean                  # rescans, shows the safe items, asks, then cleans
rtc clean --all --deps     # also items to review and other build folders
rtc undo --list            # the journal; rtc undo restores deleted branches
rtc auto --dry-run         # what automatic tidying would take right now
rtc backup                 # which projects could be cloned back from their remote
rtc caches                 # machine-wide caches; rtc caches clean <id>
rtc tips                   # suggested settings; rtc tips apply <id>
```

`rtc help` lists every command and flag.

### The MCP server

Give coding agents the same view of the machine:

```sh
claude mcp add --scope user range-ta-chambre -- "/Applications/Range ta chambre.app/Contents/MacOS/rtc" mcp
```

Tools: `dev_env_status`, `list_projects`, `cleanup_candidates`, `list_caches`, `clean` (dry run by default) and
`optimization_tips`. Details and the JSON snippet for other clients: [docs/mcp.md](docs/mcp.md).

## Safety model

The short version; the full rules are in [docs/safety.md](docs/safety.md).

- **Worktrees and branches.** "Done" needs a proof of merge (merged PR containing the local tip, or an ancestry merge
  with commits of its own) and a proof of abandonment (remote branch gone). Anything active in the last 48 hours, with
  a process inside, or checked out anywhere is left alone. Worktrees are removed without `--force`, so git refuses if
  anything is uncommitted; branches are deleted with `-d`, and `-D` only with the merged-PR proof.
- **Journal and undo.** Every worktree removal and branch deletion is written to
  `~/Library/Logs/range-ta-chambre/actions.jsonl` before it happens, with the tip commit. `rtc undo` or "Recently
  deleted" in the app recreates deleted branches.
- **Folders.** Only known regenerable names, inside your home folder. Ambiguous names (`dist`, `build`, `out`) only
  when git ignores them in a tracked tree, so vendored code is never mistaken for build output.
- **Docker.** Removing images takes two confirmations; the second lists the exact images, fetched at that moment.
  Volumes are never touched.
- **Time Machine.** Projects are rated `recoverable`, `partly` (with the reasons: uncommitted files, unpushed
  branches, stashes, `.env` or database files) or `local-only` before you can leave them out of backups; only
  `recoverable` ones are preselected, and `local-only` ones are never offered.
- **Automatic tidying** is off by default. When on, it takes only build folders of idle projects, metadata of deleted
  worktree folders, "done" worktrees idle for 7 days, and old Docker leftovers. Never anything to review, caches that
  are slow to rebuild, or backup settings.

## Configuration

`~/.config/range-ta-chambre/config.json`, edited from Settings or by hand (`rtc config` prints it):

```json
{
  "roots" : [ "~/Projects" ],
  "staleDays" : 30,
  "useGitHub" : true,
  "minFreeDiskGB" : 20,
  "maxAgentSessions" : 4,
  "maxLoadPerCore" : 1.5,
  "autoTidy" : false,
  "autoTidyIntervalHours" : 24,
  "autoTidyArtifacts" : true,
  "autoTidyWorktrees" : true,
  "autoTidyDocker" : true
}
```

`useGitHub` asks `gh pr list` for pull request states, which is how squash merges are recognised. The last scan is
cached in `~/Library/Caches/range-ta-chambre/last-scan.json`.

## Updates and releases

The app checks for updates daily (Settings > Updates, or Range ta chambre > Check for Updates…). Updates are signed
with an EdDSA key held by the maintainer and verified by the app, and they wait until any clean is finished. Releases
are built by [GitHub Actions](.github/workflows/build.yml) from `v*` tags; every push to `main` also produces a
downloadable build artifact. How releases are made: [docs/development.md](docs/development.md#releases-and-updates).
Changes: [CHANGELOG.md](CHANGELOG.md).

## Building with the Command Line Tools only

No Xcode needed: `swift build`, `swift run rtc-tests` (the self-checks), `scripts/bundle.sh`. Because the Command Line
Tools lack Xcode's macro plugins and test frameworks, the app avoids `@State` and other macros (it uses
`@LocalState`, an alias of `SwiftUI.State`) and the tests are a plain executable. Details, launch arguments and the
demo mode: [docs/development.md](docs/development.md). Contributions: [CONTRIBUTING.md](CONTRIBUTING.md).

## Status

This is young software, and it deletes things. It is careful by design (proofs before "done", no forced removals, a
journal, two confirmations for images), but read what a confirmation says before you accept it. To see what would
happen without changing anything:

- `rtc todo` and `rtc clean` (which asks before acting) show the candidates;
- `rtc auto --dry-run` shows what automatic tidying would take;
- the MCP `clean` tool is a dry run unless told otherwise;
- `--demo` opens the app on invented data, with every action disabled.

Found a problem that could delete or expose data? See [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
