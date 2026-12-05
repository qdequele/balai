import Foundation

/// A fictional machine for screenshots and demos (`--demo` / `RTC_DEMO=1` in the app).
/// Every name and path is invented, under a home folder that does not exist (`/Users/demo`),
/// so nothing from the real disk can show up and no action could reach a real file.
public enum DemoData {
    public static let home = "/Users/demo"
    static let code = home + "/Code"

    static func ago(_ days: Double, _ now: Date) -> Date { now.addingTimeInterval(-days * 86400) }

    static func artifact(_ path: String, _ kind: ArtifactKind, _ tool: String, _ gb: Double, days: Double, now: Date) -> Artifact {
        var a = Artifact(path: path, kind: kind, tool: tool, sizeBytes: Int64(gb * 1e9))
        a.modified = ago(days, now)
        return a
    }

    static func worktree(_ repo: String, _ name: String, branch: String?, verdict: Verdict, reason: String,
                         days: Double, gb: Double, now: Date, dirty: Int = 0, locked: Bool = false,
                         merged: Bool = false, inUse: Bool = false, artifacts: [Artifact] = []) -> Worktree {
        var w = Worktree(path: "\(repo)/.claude/worktrees/\(name)", branch: branch, head: "0000000")
        w.verdict = verdict; w.reason = reason; w.lastActivity = ago(days, now)
        w.sizeBytes = Int64(gb * 1e9); w.dirtyFiles = dirty; w.isLocked = locked
        w.branchFullyMerged = merged; w.processInside = inUse; w.artifacts = artifacts
        return w
    }

    static func safety(_ level: BackupSafety.Level, uncommitted: Int = 0, unpushed: [String] = [], stashes: Int = 0,
                       precious: [String] = []) -> BackupSafety {
        .classify(hasRemote: level != .localOnly, uncommitted: uncommitted, unpushedBranches: unpushed, stashes: stashes,
                  preciousIgnored: precious, preciousIgnoredCount: precious.count, otherIgnoredCount: 0)
    }

    public static func scan(now: Date = Date()) -> ScanResult {
        var projects: [Project] = []

        // A busy web shop: worktrees in every state.
        let shop = code + "/acme-storefront"
        var p = Project(path: shop, isGit: true)
        p.remoteURL = "git@github.com:acme/storefront.git"; p.defaultBranch = "main"; p.currentBranch = "main"
        p.stacks = ["node", "docker"]; p.lastActivity = ago(0.2, now); p.sizeBytes = 9_800_000_000; p.processInside = true
        p.artifacts = [artifact(shop + "/node_modules", .deps, "node", 1.4, days: 1, now: now),
                       artifact(shop + "/.next", .build, "next", 0.6, days: 0.2, now: now)]
        p.worktrees = [
            worktree(shop, "checkout-redesign", branch: "feat/checkout-redesign", verdict: .done,
                     reason: "PR #212 merged, remote branch deleted", days: 12, gb: 1.6, now: now, merged: true,
                     artifacts: [artifact(shop + "/.claude/worktrees/checkout-redesign/node_modules", .deps, "node", 1.3, days: 12, now: now)]),
            worktree(shop, "fix-coupon-rounding", branch: "fix/coupon-rounding", verdict: .done,
                     reason: "merged into main, remote branch deleted", days: 9, gb: 1.2, now: now),
            worktree(shop, "search-facets", branch: "feat/search-facets", verdict: .review,
                     reason: "merged into main, but the remote branch still exists or was never pushed", days: 6, gb: 1.1, now: now),
            worktree(shop, "old-spike", branch: "spike/graphql", verdict: .stale,
                     reason: "no activity since 2 months ago", days: 64, gb: 0.9, now: now),
            worktree(shop, "dark-mode", branch: "feat/dark-mode", verdict: .dirty,
                     reason: "4 uncommitted files", days: 0.5, gb: 1.4, now: now, dirty: 4,
                     artifacts: [artifact(shop + "/.claude/worktrees/dark-mode/node_modules", .deps, "node", 1.2, days: 2, now: now)]),
            worktree(shop, "agent-onboarding", branch: "claude/onboarding-copy", verdict: .locked,
                     reason: "locked, probably in use by an agent", days: 0.1, gb: 1.3, now: now, locked: true, inUse: true,
                     artifacts: [artifact(shop + "/.claude/worktrees/agent-onboarding/node_modules", .deps, "node", 1.2, days: 0.1, now: now)]),
            worktree(shop, "fresh-start", branch: "claude/fresh-start", verdict: .active,
                     reason: "no commits yet", days: 0.3, gb: 0.1, now: now),
            worktree(shop, "gone-folder", branch: nil, verdict: .prunable,
                     reason: "folder is gone, only git metadata is left", days: 40, gb: 0, now: now),
        ]
        var merged = BranchInfo(name: "chore/bump-deps", head: "1111111")
        merged.verdict = .done; merged.reason = "PR #198 merged, remote branch deleted"; merged.upstreamGone = true
        merged.lastCommit = ago(20, now); merged.branchFullyMerged = true
        var kept = BranchInfo(name: "feat/wishlist", head: "2222222")
        kept.verdict = .review; kept.reason = "PR #205 merged, but the remote branch still exists or was never pushed"
        kept.lastCommit = ago(8, now)
        p.branches = [merged, kept]
        p.backup = safety(.partly, uncommitted: 4, unpushed: ["feat/dark-mode"])
        projects.append(p)

        // A Rust service with a big target folder and an agent at work.
        let api = code + "/orbit-api"
        p = Project(path: api, isGit: true)
        p.remoteURL = "git@github.com:acme/orbit-api.git"; p.defaultBranch = "main"; p.currentBranch = "main"
        p.stacks = ["rust"]; p.lastActivity = ago(0.1, now); p.sizeBytes = 7_400_000_000
        p.artifacts = [artifact(api + "/target", .build, "cargo", 5.9, days: 0.1, now: now)]
        p.worktrees = [worktree(api, "rate-limits", branch: "claude/rate-limits", verdict: .active,
                                reason: "a running process works in it", days: 0.05, gb: 1.1, now: now, inUse: true,
                                artifacts: [artifact(api + "/.claude/worktrees/rate-limits/target", .build, "cargo", 0.9, days: 0.05, now: now)])]
        p.backup = safety(.recoverable)
        projects.append(p)

        // Untouched for months: its folders are safe to clean.
        let garden = code + "/pixel-garden"
        p = Project(path: garden, isGit: true)
        p.remoteURL = "git@github.com:alex/pixel-garden.git"; p.defaultBranch = "main"; p.currentBranch = "main"
        p.stacks = ["python"]; p.lastActivity = ago(97, now); p.sizeBytes = 2_300_000_000
        p.artifacts = [artifact(garden + "/.venv", .venv, "python", 1.7, days: 97, now: now),
                       artifact(garden + "/.pytest_cache", .cache, "python", 0.01, days: 97, now: now)]
        p.backup = safety(.recoverable)
        projects.append(p)

        let docs = code + "/lighthouse-docs"
        p = Project(path: docs, isGit: true)
        p.remoteURL = "git@github.com:acme/lighthouse-docs.git"; p.defaultBranch = "main"; p.currentBranch = "main"
        p.stacks = ["node"]; p.lastActivity = ago(45, now); p.sizeBytes = 1_100_000_000
        p.artifacts = [artifact(docs + "/node_modules", .deps, "node", 0.8, days: 45, now: now),
                       artifact(docs + "/.docusaurus", .build, "docusaurus", 0.05, days: 45, now: now)]
        p.backup = safety(.recoverable)
        projects.append(p)

        let ml = code + "/atlas-ml"
        p = Project(path: ml, isGit: true)
        p.remoteURL = "git@github.com:alex/atlas-ml.git"; p.defaultBranch = "main"; p.currentBranch = "experiments"
        p.stacks = ["python"]; p.lastActivity = ago(3, now); p.sizeBytes = 3_900_000_000
        p.artifacts = [artifact(ml + "/.venv", .venv, "python", 2.6, days: 3, now: now)]
        p.backup = safety(.partly, stashes: 1, precious: [".env", "data/runs.sqlite"])
        projects.append(p)

        let cli = code + "/tiny-cli"
        p = Project(path: cli, isGit: true)
        p.remoteURL = "git@github.com:alex/tiny-cli.git"; p.defaultBranch = "main"; p.currentBranch = "main"
        p.stacks = ["go"]; p.lastActivity = ago(14, now); p.sizeBytes = 48_000_000
        p.backup = safety(.recoverable)
        projects.append(p)

        let notes = code + "/scratch-notes"
        p = Project(path: notes, isGit: true)
        p.stacks = []; p.lastActivity = ago(2, now); p.sizeBytes = 12_000_000
        p.backup = safety(.localOnly)
        projects.append(p)

        return ScanResult(date: now.addingTimeInterval(-600), roots: ["~/Code"],
                          projects: projects.sorted { $0.sizeBytes > $1.sizeBytes }, duration: 7, gitHubChecked: true)
    }

    public static func caches() -> [CacheEntry] {
        func e(_ id: String, _ name: String, _ category: String, _ detail: String, _ safety: CacheEntry.Safety,
               _ gb: Double, _ command: [String]? = nil) -> CacheEntry {
            var c = CacheEntry(id: id, name: name, category: category, detail: detail, safety: safety, command: command)
            c.sizeBytes = Int64(gb * 1e9)
            return c
        }
        return [
            e("docker-images", "Docker images", "Containers", "23 images, 14.2GB in total. Cleaning removes every image no container uses, current ones included: they have to be pulled or rebuilt again.", .careful, 9.6, ["docker", "image", "rm", "<every image no container uses>"]),
            e("docker-old-builds", "Older Docker builds", "Containers", "6 images superseded by a newer build of the same Compose service, 2 untagged leftovers of rebuilds.", .careful, 3.1, ["docker", "image", "rm", "<8 older builds>"]),
            e("docker-build", "Docker build cache", "Containers", "2.4GB of layer cache. The next builds start cold.", .safe, 2.4, ["docker", "builder", "prune", "-f"]),
            e("docker-volumes", "Docker volumes", "Containers", "12 volumes, 3.8GB. They hold data (databases!), so prune them yourself with `docker volume prune`.", .info, 3.8),
            e("npm", "npm cache", "JavaScript", "Downloaded tarballs. Re-fetched on the next install.", .safe, 2.9, ["npm", "cache", "clean", "--force"]),
            e("pnpm", "pnpm store", "JavaScript", "Content-addressed store. Prune only drops packages no project links to.", .safe, 1.8, ["pnpm", "store", "prune"]),
            e("cargo-registry", "Cargo registry", "Rust", "Downloaded crates and extracted sources.", .safe, 1.6),
            e("rustup", "Rust toolchains", "Rust", "Installed toolchains. Remove old ones with `rustup toolchain uninstall`.", .info, 4.4),
            e("uv", "uv cache", "Python", "uv wheels, builds and Python downloads.", .safe, 2.2, ["uv", "cache", "clean"]),
            e("playwright", "Playwright browsers", "Test browsers", "Bundled Chromium/Firefox/WebKit builds. Old versions pile up.", .careful, 1.9),
            e("derived-data", "Xcode DerivedData", "Apple", "Build products and indexes for every Xcode project.", .safe, 6.3),
            e("homebrew", "Homebrew downloads", "Tools", "Bottles and old versions.", .safe, 1.1, ["brew", "cleanup", "-s", "--prune=all"]),
        ].sorted { $0.sizeBytes > $1.sizeBytes }
    }

    public static func stats(now: Date = Date()) -> SystemSnapshot {
        var s = SystemSnapshot()
        s.date = now
        s.diskTotal = 994_000_000_000; s.diskFree = 63_000_000_000
        s.memTotal = 36_000_000_000; s.memUsed = 27_500_000_000; s.swapUsed = 1_200_000_000
        s.memoryPressure = "warning"; s.load1 = 7.8; s.load5 = 6.1; s.cores = 12
        func agent(_ pid: Int, _ name: String, _ cwd: String, _ procs: Int, _ gb: Double, _ cpu: Double,
                   _ launcher: String, _ child: String?) -> AgentSession {
            AgentSession(pid: pid, agent: name, cwd: cwd, processCount: procs, rssBytes: Int64(gb * 1e9), cpu: cpu,
                         heaviestChild: child, launcher: launcher)
        }
        s.agents = [
            agent(4012, "Claude Code", code + "/acme-storefront/.claude/worktrees/agent-onboarding", 7, 2.1, 38, "Claude", "next-server (840 MB)"),
            agent(4388, "Claude Code", code + "/orbit-api/.claude/worktrees/rate-limits", 5, 1.7, 61, "Terminal", "rust-analyzer (1.1 GB)"),
            agent(5120, "Codex", code + "/atlas-ml", 3, 0.6, 4, "Ghostty", "python (210 MB)"),
        ]
        func proc(_ pid: Int, _ name: String, _ gb: Double, _ cpu: Double) -> ProcInfo {
            ProcInfo(pid: pid, ppid: 1, rssBytes: Int64(gb * 1e9), cpu: cpu, args: name)
        }
        s.topProcesses = [proc(901, "Docker", 3.2, 6), proc(4390, "rust-analyzer", 1.1, 22), proc(4020, "next-server", 0.84, 9),
                          proc(4012, "claude", 0.7, 12), proc(4388, "claude", 0.5, 8), proc(777, "Safari", 0.45, 2),
                          proc(5122, "python", 0.21, 3), proc(333, "Finder", 0.12, 0)]
        s.warnings = [
            "Only 63 GB free on disk (limit: 80 GB). Clean up before installing or building.",
            "Memory pressure is warning, 1,2 GB of swap in use. Avoid starting heavy builds.",
        ]
        return s
    }

    public static func tips() -> [Optimization] {
        [
            Optimization(id: "mcp-claude", title: "Give coding agents eyes on the machine",
                         summary: "Register the range-ta-chambre MCP server in Claude Code (user scope).",
                         detail: "Agents get `dev_env_status`, `list_projects`, `cleanup_candidates`, `list_caches` and a dry-run-first `clean` tool.",
                         state: .available, actionLabel: "Register in Claude Code"),
            Optimization(id: "cargo-shared-target", title: "One Cargo target directory for every worktree",
                         summary: "Set `build.target-dir` so worktrees and clones stop rebuilding and storing the same crates.",
                         detail: "Each agent worktree of a Rust project otherwise grows its own multi-gigabyte `target/`.",
                         state: .available, actionLabel: "Set to ~/.cache/cargo-target"),
            Optimization(id: "tm-exclude", title: "Keep build folders out of Time Machine",
                         summary: "Exclude the 14 dependency and build folders found by the last scan from backups.",
                         detail: "Backing up `node_modules` and `target` costs CPU, I/O and backup space for files that are regenerated anyway.",
                         state: .available, note: "3/14 excluded", actionLabel: "Exclude them"),
            Optimization(id: "tm-projects", title: "Keep clonable projects out of Time Machine",
                         summary: "4 projects are fully pushed and could be cloned again: 10,8 GB less to back up.",
                         detail: "Excluding a whole project also drops what exists only on this Mac. Each project is checked first; projects without a remote are never proposed.",
                         state: .available, actionLabel: "Review projects…"),
            Optimization(id: "git-fetch-prune", title: "Let git forget deleted remote branches",
                         summary: "Set `fetch.prune = true` globally.",
                         detail: "After a PR is merged and its branch deleted, the next fetch drops the remote-tracking ref.",
                         state: .applied, actionLabel: "Apply"),
            Optimization(id: "auto-tidy-agent", title: "Keep it tidy while the app is closed",
                         summary: "A LaunchAgent runs `rtc auto` every day at 11:00.",
                         detail: "It does the same narrow, journaled clean as the app's automatic mode.",
                         state: .available, actionLabel: "Install", removeLabel: "Remove"),
        ]
    }

    public static func images(for entryID: String, now: Date = Date()) -> [Caches.ImageRemoval] {
        let names = entryID == "docker-old-builds"
            ? ["storefront-web:pr-198", "storefront-web:pr-205", "orbit-api:dev-0412", "untagged 3f9a1c2b7d40"]
            : ["postgres:16-alpine", "node:22-bookworm", "redis:7", "storefront-web:latest", "orbit-api:dev"]
        return names.enumerated().map { i, name in
            Caches.ImageRemoval(id: "demo-\(i)", name: name, sizeBytes: Int64(1.9e9) - Int64(i) * 300_000_000,
                                uniqueBytes: Int64(0.9e9) - Int64(i) * 150_000_000, created: ago(Double(3 + i * 9), now))
        }
    }

    public static func deletedBranches(now: Date = Date()) -> [JournalEntry] {
        [JournalEntry(id: "demo-1", date: ago(2, now), kind: .branch, repo: code + "/acme-storefront", branch: "fix/typo-footer",
                      tip: "9f3c2a17e4b0", worktreePath: nil, result: "ok")]
    }

    public static func tally(now: Date = Date()) -> Tally {
        Tally(totalBytes: 73_400_000_000, cleanups: 214, since: ago(47, now))
    }

    public static func lastAutoRun(now: Date = Date()) -> JournalEntry {
        JournalEntry(id: "demo-run", date: ago(1, now), kind: .run, repo: "", branch: nil, tip: nil, worktreePath: nil,
                     result: "ok", bytes: 4_200_000_000, note: "3 folders, 1 worktrees, 1 branches, docker prune")
    }
}
