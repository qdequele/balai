# Safety model

Balai deletes things: worktrees, branches, dependency and build folders, caches, Docker images. These are
the rules it follows. They are enforced in `Sources/BalaiCore` (shared by the app, the `balai` CLI and the MCP server) and
covered by the self-checks in `Sources/balai-tests`.

## Worktrees and branches

**Merged does not mean finished.** A worktree or branch is `done`, and only then may its branch be deleted, when both
hold:

- **proof of merge**: a merged pull request that contains the local tip, or an ancestry merge into the default branch
  of a branch that has commits of its own;
- **proof of abandonment**: the remote branch is gone (`[gone]` upstream).

Merged with the remote branch still there, never pushed, or never used (no commits of its own) is `review`: the
worktree folder may be offered, unselected, and the branch is kept.

Always `active`, whatever the merge state:

- activity in the last 48 hours (commit date, or the worktree's index, HEAD or reflog);
- a running process whose working directory is inside the worktree (one `lsof` pass per scan);
- a branch checked out anywhere, the main checkout included.

How things are removed:

- Worktrees: `git worktree remove` without `--force`, so git refuses when anything is uncommitted or untracked.
- Branches: `git branch -d`. `git branch -D` is used only with the merged-pull-request proof (squash merges are
  invisible to `-d`).
- In the app nothing but stale build and dependency folders is preselected. Worktrees and branches are always ticked by
  hand, and the confirmation states separately how many folders, worktrees and branches will go.
- `balai clean` rescans before acting and asks for confirmation unless `--yes` is passed.

**Checked again right before acting.** The app can clean from a scan made hours ago, and the MCP server from one up to
10 minutes old, while an agent keeps working. Just before each item goes (`Recheck` in `Cleanup.swift`, used by the
app, the CLI, the MCP server and automatic tidying), it is kept, with "rescan to see it again", when:

- the worktree's HEAD or the branch is no longer the commit the scan saw (`git branch -D` would drop the new commits);
- the worktree was worked on since the scan (commit date, index, HEAD or reflog newer than the scan saw);
- a running process now has its working directory inside the worktree.

## Journal and undo

Before any worktree removal or branch deletion, a line is appended to `~/Library/Logs/balai/actions.jsonl`
with the time, repository, branch, tip commit and worktree path, then a second line with the outcome. This happens in
the lowest layer, so the app, `balai` and the MCP `clean` tool all go through it. Time Machine exclusion changes,
automatic tidy runs and Docker image removals are journaled too.

- `balai undo --list` shows the journal.
- `balai undo` (or "Recently deleted" > Restore in Tidy) recreates deleted branches at their recorded tip with
  `git branch <name> <sha>`, refusing if a branch with that name exists.

A removed worktree's files cannot be brought back (git refused to remove it if it held uncommitted work); its branch
can.

## Dependency and build folders

- Only known regenerable names are deleted, only inside your home directory, never a top-level folder.
- `target`, `.venv`, `build`, `Pods`, ... need their marker file (`Cargo.toml`, `pyvenv.cfg`, `Podfile`, ...).
- Ambiguous names (`dist`, `build`, `out`, `coverage`, `.cache`, ...) count only when git ignores that folder itself, in
  a tracked tree. Inside an ignored parent (a downloaded WordPress core, `vendor/`, a checked-out SDK) they are left alone.
- Extra Cargo target directories (`target-*` next to `Cargo.toml`, carrying Cargo's `CACHEDIR.TAG`) count as `target`.
  A tree is reported once, at its highest regenerable level.
- Also covered: `node_modules`, `.next`, `.nuxt`, `.svelte-kit`, `.turbo`, `.vite`, `.parcel-cache`, `.swc`, `.astro`,
  `.docusaurus`, `.pnpm-store`, `.gradle`, `DerivedData`, `.mypy_cache`, `.ruff_cache`, `.pytest_cache`, `.tox`,
  `test-results`, `playwright-report`, `storybook-static`, and more (see `ArtifactRules` in `Scanner.swift`).
- Never touched: folders holding local state (`.vercel`, `.wrangler`, `.terraform`), databases, single files
  (`.eslintcache`, `*.tsbuildinfo`).
- Folders of projects untouched for the stale delay (30 days by default) are proposed and preselected under "Safe to
  clean". Every other one, in main checkouts and worktrees alike, is listed under "Dependencies and build folders":
  never preselected, filterable by kind and age, and "select all shown" skips folders of a checkout where a process is
  running ("in use"). Deleting them keeps the checkout, its branch and its uncommitted work.
- Right before a folder is deleted, the processes are listed again: a folder whose checkout was not "in use" at the
  scan but now has a process working in it (a dev server started since) is kept. Agents in worktrees nested in the
  checkout do not count for the checkout's own folders.
- "Clean everything" on the Overview takes what is under "Safe to clean" plus the dependency and build folders that are
  not "in use", after a confirmation that counts what goes and what is left alone. It never takes worktrees that are
  "Worth a look", folders in use, or machine-wide caches, and it deletes through the same `Cleaner` as the rest.

## Caches and Docker

- Caches are cleaned with their own tool when there is one (`npm cache clean`, `brew cleanup`, `uv cache clean`, ...).
  Informational entries (toolchains, Ollama models, agent histories) are never cleaned from here.
- The shared Cargo target directory (`CARGO_TARGET_DIR` or `build.target-dir`) is only offered when it is an existing
  absolute directory that is neither `/` nor your home folder. "Cargo target: incremental" empties only each profile's
  `incremental/` folder; "Cargo target dir (shared)" is rated careful and empties the whole directory (the directory
  itself stays), so every project rebuilds from scratch. Both only act on paths Balai resolves itself, never on caller-provided ones.
- Docker volumes are never touched; stopped containers and the build cache use Docker's own prune commands.
- Removing images ("Docker images", every image no container uses; "Older Docker builds", images superseded by a
  newer build of the same Compose service plus untagged leftovers) takes **two confirmations**. The second is a sheet
  listing the exact images (name, size, age, total), fetched at that moment. If Docker cannot be queried nothing is
  offered. Exactly the listed images that are still eligible are removed with `docker image rm`, without `--force`;
  never a blanket `prune -a`.
- `balai caches clean <id>` asks twice for these two (or `--yes --yes-really`). MCP `clean` refuses them with
  `dry_run=false` unless `confirm_images: true`, and the dry run returns the image list.

## Time Machine

- "Keep build folders out of Time Machine" tags dependency and build folders with the sticky exclusion attribute
  (`com.apple.metadata:com_apple_backup_excludeItem`, the same value `tmutil addexclusion` writes).
- Whole projects can be left out too, which drops everything that exists only on this Mac. Each git project is rated:
  - `recoverable`: it has a remote and nothing below;
  - `partly`: it has a remote, but there are uncommitted files, branches or detached worktrees with commits no remote
    has, stashes, or ignored files that look precious (`.env*`, `*.db`, `*.sqlite*`, `*.pem`, `*.key`, `*.p12`,
    `secrets*`); the reasons are listed;
  - `local-only`: no remote. Never offered.
- Only `recoverable` projects are preselected. `partly` ones need ticking and a confirmation (`--force` in the CLI).
  When an excluded project later gains local-only work, Tidy says so, with "Include again".
- Every exclusion can be undone (Include again, `balai backup include`). No MCP tool changes exclusions.

## Automatic tidying

Off by default (`autoTidy` in the configuration, or Settings > "Keep it tidy automatically"). When on, it takes only:

- dependency and build folders of projects and worktrees idle for the stale delay;
- leftover git metadata of worktrees whose folder is already gone (`git worktree prune`);
- worktrees and their branches that are `done` (rules above) with no activity for 7 days;
- Docker untagged images and build cache older than 7 days (`docker image prune -f`,
  `docker builder prune -f --filter until=168h`).

It never takes anything rated `review`, dependencies of checkouts in use, slow-to-rebuild or informational caches,
package manager stores, tagged images, containers, volumes, or Time Machine exclusions. Preview with
`balai auto --dry-run` or Settings > "Preview now"; MCP `cleanup_candidates` marks the items it would take with
`auto_tidy: true`. Each run is journaled.

## Settings that change config files

Optimizations change one file each, only when you click, and back it up next to itself as `<file>.balai-backup`
(`~/.cargo/config.toml`, `~/.claude/settings.json`); git settings go through `git config --global`.
