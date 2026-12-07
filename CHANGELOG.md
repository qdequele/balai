# Changelog

All notable changes to Balai (called Range ta chambre until 0.3.0). Versions follow the `v*` release tags.

## [Unreleased]

## [0.7.0] - 2026-12-07

### Changed
- A lighter look. Sections are in a sidebar instead of a segmented control, pages open with a serif title, and cards
  are white with a hairline border. Buttons are capsules, with black for the main action.
- The Overview leads with what can be freed, as a large figure next to one line per kind of item. "Tidied so far" sits
  beside the "Clean everything" button, and disk, memory, CPU and agents are now rows.
- Tidy lists items with an icon per kind. The selection and its "Coup de balai" button float at the bottom.
- Free disk space and the last scan are now at the bottom of the sidebar, in place of the status bar.
- A new app icon: a straw broom sweeping, on a dark tile.

## [0.6.1] - 2026-12-07

### Fixed
- Cleaning acted on the verdicts of the last scan, which in the app can be hours old. Each item is now checked again
  right before it goes, in the app, `balai clean`, the MCP server and automatic tidying alike: a worktree or branch with
  new commits, a worktree worked on since the scan, or a worktree or checkout where a process started since is kept,
  with "rescan to see it again". Before, a branch with commits made after the scan could be deleted with
  `git branch -D` (the journal still let `balai undo` bring it back).

## [0.6.0] - 2026-12-06

### Added
- "Clean everything" on the Overview: one button, with a confirmation, for all that is safe plus the dependency and
  build folders no running process is using. Worktrees that are only "worth a look" and folders in use are left alone.

### Changed
- The Overview leads with what can be freed, opt-in dependency and build folders included, instead of "0 bytes to tidy
  up" when only branches are left. "What your projects weigh" counts regenerable folders wherever they live, worktrees
  included. CPU load is shown against the number of cores, the disk meter turns orange before the limit, and a heavy
  project opens in Projects with a click.
- Tidy (formerly "À ranger"): rows read "project · folder" with the full path in the tooltip, folders of a checkout
  worked in today are tagged "active today", the button says how much it frees, and "Recently deleted" moved to the
  bottom.
- Projects: a worktree takes two lines in the side panel so names and tags no longer wrap or collapse, uncommitted
  files are shown as a count instead of a red dot, and "Exclude from Time Machine" is a regular button.
- Agents: each session is titled by its folder, sessions keep their place between refreshes, and the process list is
  grouped by program without repeating the sessions.
- Setup (formerly "Tips"): what is left to do comes first with one main button each; applied settings fold to a line.
- Wide windows keep the content in a centred column.

### Fixed
- Backticks showed as-is in Setup; commands and file names are now set as code.
- The home folder was written `/Users/<name>` instead of `~`.
- "1 finished worktrees": counts agree with their nouns.
- Load figures use the same decimal separator as sizes.

## [0.5.0] - 2026-12-06

### Added
- Caches shows the shared Cargo target directory (`build.target-dir` or `CARGO_TARGET_DIR`), which used to be invisible
  once every project and worktree built into it and often reached hundreds of GB. "Cargo target: incremental" (safe)
  empties each profile's `incremental/` folder; "Cargo target dir (shared)" (careful) empties the whole directory, so
  every project rebuilds from scratch.

### Changed
- The "One Cargo target directory" tip now warns that the shared directory never shrinks by itself and points to
  Caches.

## [0.4.0] - 2026-12-06

### Changed
- **Range ta chambre is now Balai** (French for "broom"), and the `rtc` command is `balai`. An existing install is
  carried over on first launch: configuration, journal and the "tidied so far" count move to `~/.config/balai` and
  `~/Library/Logs/balai`, and the daily job from Tips is reinstalled under its new name. `rtc` links, scripts and MCP
  registrations keep working through an alias inside the app; use `balai` from now on (Tips > "Install the `balai`
  command"). The app updated in place keeps its old file name in Applications; rename it in Finder if you like.
- The app and the disk image are signed with a Developer ID and notarized by Apple: they open without the Gatekeeper
  detour (right-click > Open, or `xattr`). Installed versions update to the signed one on their own.

## [0.3.0] - 2026-12-05

### Added
- "Tidied so far": a running total of everything cleaned by the app, `rtc` and the MCP server, with steps at 1 GB,
  10 GB, 100 GB, 1 TB and so on up to 1 EB. Shown on the Overview, in the menu bar item and in `rtc status`; passing
  a step is announced. MCP `dev_env_status` and `clean` report it as `tidied`. The count is kept in
  `~/.config/range-ta-chambre/tally.json` and starts from what the journal already recorded.
- Whole projects and Time Machine: each git project is rated `recoverable`, `partly` (with the reasons: uncommitted
  files, unpushed branches, stashes, `.env` or database files) or `local-only`. Recoverable projects can be left out of
  Time Machine from Tips or the Projects screen; À ranger warns when an excluded project gains local-only work.
  `rtc backup [exclude|include]`; MCP `list_projects` reports the rating.
- "Dependencies and build folders" in À ranger: every `node_modules`, `.next`, `target`, `.venv`... of active
  projects and worktrees, opt-in, with filters by kind and age and an "in use" tag. `rtc clean --deps`.
- `rtc caches clean <id>`.
- `.swc`, `.astro`, `.docusaurus` and `.pnpm-store` are recognised; extra Cargo `target-*` folders count as one item.
- A demo mode (`--demo`) with invented data, used for the screenshots.
- A disk image (`Range-ta-chambre-<version>.dmg`, drag to Applications), built in CI and attached to releases;
  `scripts/bundle.sh --dmg` locally.

### Changed
- Removing Docker images takes two confirmations; the second lists the exact images, fetched at that moment, and
  only those are removed (no more blanket `docker image prune -a`). MCP `clean` needs `confirm_images: true` for them.
- Release builds attach a `SHA256SUMS.txt` and take their notes from this file.

### Fixed
- A build folder that cannot be fully deleted because something inside belongs to another user (root, after a `sudo`
  build) now says which item and gives the command to remove it; what was freed before the stop is reported.
- `dist`, `build` and similar folders inside a git-ignored parent (vendored code, a downloaded CMS core) are no longer
  proposed for deletion.
- Nested build folders inside an extra Cargo target directory are reported once, at the top.

## [0.2.0] - 2026-11-22

First release.

- Native macOS app (SwiftUI) with Overview, À ranger, Projects, Caches, Agents and Tips, and a menu bar item.
- Finds projects, git worktrees, branches and regenerable folders; decides what is finished with a proof of merge
  and a proof of abandonment, and keeps anything active, running or checked out.
- Cleans without forcing: `git worktree remove` without `--force`, `git branch -d` (`-D` only for merged pull
  requests). Every deletion is journaled; `rtc undo` and "Recently deleted" restore branches.
- Machine-wide caches (npm, pnpm, Cargo, uv, Xcode, Homebrew, Docker, ...), including older Docker builds.
- Coding agent sessions (Claude Code, Codex, Gemini CLI, ...) with memory, CPU and launcher, and limit warnings.
- Tips: MCP registration, shared Cargo target, sccache, Time Machine exclusion of build folders (fast, direct
  attribute), `fetch.prune`, Claude Code retention, a daily LaunchAgent.
- Opt-in automatic tidying limited to what is obvious (`rtc auto`).
- `rtc` CLI and `rtc mcp` MCP server.
- Universal build on GitHub Actions; auto-updates with Sparkle 2 and EdDSA-signed releases.

[Unreleased]: https://github.com/qdequele/balai/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/qdequele/balai/releases/tag/v0.2.0
