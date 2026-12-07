import Foundation

/// Automatic tidying with a deliberately narrow idea of "obvious". The app, `balai auto`
/// and the MCP server all use `plan`, so they always agree on what it would take.
///
/// Taken automatically:
/// - dependency/build folders of projects and worktrees idle for `staleDays`
///   (same name and location checks as every other deletion);
/// - metadata of worktrees whose folder is already gone (`git worktree prune`);
/// - worktrees and their branches only when the scan says `done` (merge proven, remote
///   branch gone, nothing uncommitted, not locked, no process inside, idle for 48 h)
///   and nothing happened for at least `minIdleDays`;
/// - Docker: dangling images and build cache older than 7 days.
/// Never automatic: anything to review, dependencies of worktrees in use, careful or
/// informational caches, package manager stores, Docker volumes and containers.
public enum AutoTidy {
    public static let minIdleDays = 7
    public static let dockerSteps: [[String]] = [
        ["docker", "image", "prune", "-f"],
        ["docker", "builder", "prune", "-f", "--filter", "until=168h"],
    ]

    public static let rules: [(take: Bool, text: String)] = [
        (true, "Dependency and build folders (node_modules, target, .venv…) of projects and worktrees untouched for your stale delay"),
        (true, "Leftover git metadata of worktrees whose folder is already gone"),
        (true, "Worktrees and their branches when the work is proven merged, the remote branch is deleted, nothing is uncommitted, nothing runs in it and nothing happened for 7 days"),
        (true, "Docker: untagged images and build cache older than 7 days"),
        (false, "Anything marked “worth a look”, branches whose remote still exists, branches never used"),
        (false, "Dependencies of worktrees you are still using"),
        (false, "Package manager stores, test browsers, toolchains and other slow-to-rebuild caches"),
        (false, "Docker volumes, containers and tagged images"),
    ]

    /// What an automatic run would clean in this scan. Pure: no disk or network access.
    public static func plan(scan: ScanResult, config: BalaiConfig, now: Date = Date()) -> [Candidate] {
        let idle = Double(minIdleDays) * 86400
        func idleLongEnough(_ date: Date?) -> Bool { date.map { now.timeIntervalSince($0) >= idle } ?? false }

        return Candidates.compute(scan, config: config, now: now).filter { c in
            guard let p = scan.projects.first(where: { $0.path == c.repoPath }) else { return false }
            switch c.kind {
            case .artifact:
                // Only folders of stale projects or stale worktrees (`safe`), never `dependencies`.
                return config.autoTidyArtifacts && c.confidence == .safe
            case .worktree:
                guard config.autoTidyWorktrees, let w = p.worktrees.first(where: { $0.path == c.path }) else { return false }
                if w.verdict == .prunable { return c.isPrunable }
                return w.verdict == .done && c.confidence == .safe && !w.isLocked && w.dirtyFiles == 0
                    && idleLongEnough(w.lastActivity)
            case .branch:
                guard config.autoTidyWorktrees, let b = p.branches.first(where: { $0.name == c.branch }) else { return false }
                return b.verdict == .done && b.worktreePath == nil && b.upstreamGone && idleLongEnough(b.lastCommit)
            }
        }
    }

    public struct Report {
        public var planned: [Candidate] = []
        public var outcomes: [(Candidate, CleanOutcome)] = []
        public var docker: [(command: String, ok: Bool, freed: Int64, message: String)] = []
        public var dryRun = true
        public var freedBytes: Int64 {
            outcomes.filter { $0.1.ok }.reduce(0) { $0 + $1.1.freedBytes } + docker.reduce(0) { $0 + $1.freed }
        }
        public var failures: [String] {
            outcomes.filter { !$0.1.ok }.map { "\($0.0.title): \($0.1.message)" }
                + docker.filter { !$0.ok }.map { "\($0.command): \($0.message)" }
        }
    }

    /// `docker ... prune` prints "Total reclaimed space: 1.2GB".
    static func reclaimed(_ output: String) -> Int64 {
        guard let line = output.split(separator: "\n").last(where: { $0.contains("reclaimed space") }),
              let value = line.split(separator: ":").last else { return 0 }
        return Caches.parseDockerSize(value.trimmingCharacters(in: .whitespaces))
    }

    /// Runs the plan. A dry run computes it and touches nothing. Every git action goes
    /// through `Cleaner` (journaled, undoable branches); folders and Docker are journaled too.
    public static func run(scan: ScanResult, config: BalaiConfig, dryRun: Bool, now: Date = Date()) -> Report {
        var report = Report()
        report.dryRun = dryRun
        report.planned = plan(scan: scan, config: config, now: now)
        let dockerOn = config.autoTidyDocker && Shell.which("docker") != nil
        guard !dryRun else {
            if dockerOn { report.docker = dockerSteps.map { ($0.joined(separator: " "), true, 0, "would run") } }
            return report
        }
        let recheck = Recheck()
        for c in report.planned {
            let outcome: CleanOutcome
            if c.kind == .artifact {
                var entry = JournalEntry(id: UUID().uuidString, date: Date(), kind: .folder, repo: c.repoPath,
                                         branch: c.branch, tip: nil, worktreePath: c.path, result: "started", bytes: c.sizeBytes)
                Journal.append(entry)
                outcome = Cleaner.clean(c, recheck: recheck)
                entry.date = Date(); entry.result = outcome.ok ? "ok" : "failed: \(outcome.message)"
                Journal.append(entry)
            } else {
                outcome = Cleaner.clean(c, recheck: recheck)
            }
            report.outcomes.append((c, outcome))
        }
        if dockerOn {
            for step in dockerSteps {
                let r = Shell.run(step[0], Array(step.dropFirst()), timeout: 600)
                let freed = r.ok ? reclaimed(r.stdout) : 0
                Tally.add(freed)
                let message = r.ok ? "ok" : r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                report.docker.append((step.joined(separator: " "), r.ok, freed, message))
                Journal.append(JournalEntry(id: UUID().uuidString, date: Date(), kind: .docker, repo: "", branch: nil, tip: nil,
                                            worktreePath: nil, result: r.ok ? "ok" : "failed: \(message)",
                                            bytes: freed, note: step.joined(separator: " ")))
            }
        }
        let kinds = Dictionary(grouping: report.outcomes.filter { $0.1.ok }, by: { $0.0.kind }).mapValues(\.count)
        let summary = "\(kinds[.artifact] ?? 0) folders, \(kinds[.worktree] ?? 0) worktrees, \(kinds[.branch] ?? 0) branches"
            + (dockerOn ? ", docker prune" : "")
        Journal.append(JournalEntry(id: UUID().uuidString, date: Date(), kind: .run, repo: "", branch: nil, tip: nil,
                                    worktreePath: nil, result: report.failures.isEmpty ? "ok" : "failed: \(report.failures.count) skipped",
                                    bytes: report.freedBytes, note: summary))
        return report
    }

    // MARK: Background schedule

    public static let agentLabel = "com.qdequele.balai.autotidy"
    public static var agentPath: String { "\(Paths.home)/Library/LaunchAgents/\(agentLabel).plist" }

    /// A LaunchAgent running `balai auto` every day at `hour`. `balai auto` itself does nothing
    /// unless automatic tidying is switched on in the configuration.
    public static func launchAgentPlist(cliPath: String, hour: Int = 11) throws -> Data {
        let log = "\(Paths.home)/Library/Logs/balai/auto.log"
        let plist: [String: Any] = [
            "Label": agentLabel,
            "ProgramArguments": [cliPath, "auto"],
            "StartCalendarInterval": ["Hour": hour, "Minute": 0],
            "RunAtLoad": false,
            "ProcessType": "Background",
            "LowPriorityIO": true,
            "Nice": 10,
            "StandardOutPath": log,
            "StandardErrorPath": log,
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }
}
