import Foundation

/// Whether a git project could be rebuilt from its remote alone, which decides if it is
/// reasonable to leave it out of Time Machine. Excluding a project also drops everything
/// that only exists on this Mac, so the assessment lists exactly that.
public struct BackupSafety: Codable, Hashable {
    public enum Level: String, Codable {
        /// A remote exists and everything is on it: cloning again loses nothing.
        case recoverable
        /// A remote exists, but some work or files only exist here.
        case partly
        /// No remote at all: never proposed.
        case localOnly = "local-only"
    }

    public var level: Level
    public var hasRemote: Bool
    /// Uncommitted files in the checkout and the worktrees inside the project folder.
    public var uncommitted: Int
    /// Local branches (and detached worktrees) with commits that no remote has.
    public var unpushedBranches: [String]
    public var stashes: Int
    /// Git-ignored files that are not regenerable and look precious (.env, *.db, keys...), capped.
    public var preciousIgnored: [String]
    public var preciousIgnoredCount: Int
    /// Other git-ignored entries that are not known build or dependency folders.
    public var otherIgnoredCount: Int

    public var reasons: [String] {
        var r: [String] = []
        if !hasRemote { r.append("no remote: this is the only copy") }
        if uncommitted > 0 { r.append("\(uncommitted) uncommitted file\(uncommitted == 1 ? "" : "s")") }
        if !unpushedBranches.isEmpty {
            let names = unpushedBranches.prefix(3).joined(separator: ", ")
            let more = unpushedBranches.count > 3 ? " +\(unpushedBranches.count - 3)" : ""
            r.append("\(unpushedBranches.count) branch\(unpushedBranches.count == 1 ? "" : "es") with unpushed commits: \(names)\(more)")
        }
        if stashes > 0 { r.append("\(stashes) stash\(stashes == 1 ? "" : "es")") }
        if preciousIgnoredCount > 0 {
            let names = preciousIgnored.prefix(3).joined(separator: ", ")
            let more = preciousIgnoredCount > 3 ? " +\(preciousIgnoredCount - 3)" : ""
            r.append("ignored local files: \(names)\(more)")
        }
        return r
    }

    public static func classify(hasRemote: Bool, uncommitted: Int, unpushedBranches: [String], stashes: Int,
                                preciousIgnored: [String], preciousIgnoredCount: Int, otherIgnoredCount: Int) -> BackupSafety {
        let localWork = uncommitted > 0 || !unpushedBranches.isEmpty || stashes > 0 || preciousIgnoredCount > 0
        let level: Level = !hasRemote ? .localOnly : localWork ? .partly : .recoverable
        return BackupSafety(level: level, hasRemote: hasRemote, uncommitted: uncommitted, unpushedBranches: unpushedBranches,
                            stashes: stashes, preciousIgnored: preciousIgnored, preciousIgnoredCount: preciousIgnoredCount,
                            otherIgnoredCount: otherIgnoredCount)
    }
}

public enum Backup {
    static let preciousCap = 8

    /// Ignored names worth keeping: secrets, keys, local databases.
    public static func looksPrecious(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.hasPrefix(".env") || n.hasSuffix(".db") || n.contains(".sqlite") || n.hasSuffix(".pem")
            || n.hasSuffix(".key") || n.hasSuffix(".p12") || n.hasPrefix("secrets") || n.hasSuffix(".keystore")
    }

    /// Read-only assessment of a git project (called by the scanner).
    static func assess(repo: String, project p: Project) -> BackupSafety {
        let hasRemote = !Git.run(["remote"], in: repo, timeout: 5).lines.isEmpty
        let inside = p.worktrees.filter { $0.path.hasPrefix(repo + "/") }
        let uncommitted = p.dirtyFiles + inside.reduce(0) { $0 + $1.dirtyFiles }

        // Commits no remote has: every local branch, plus detached worktree heads.
        var unpushed: [String] = []
        if hasRemote {
            for name in Git.run(["for-each-ref", "refs/heads", "--format=%(refname:short)"], in: repo).lines
            where !Git.run(["rev-list", "-n", "1", "refs/heads/\(name)", "--not", "--remotes"], in: repo, timeout: 10).trimmed.isEmpty {
                unpushed.append(name)
            }
            for w in p.worktrees where w.branch == nil && !w.head.isEmpty && w.verdict != .prunable {
                if !Git.run(["rev-list", "-n", "1", w.head, "--not", "--remotes"], in: repo, timeout: 10).trimmed.isEmpty {
                    unpushed.append("detached \(w.name)")
                }
            }
        }
        let stashes = Git.run(["stash", "list"], in: repo, timeout: 5).lines.count

        // Ignored entries that are not regenerable folders or nested worktrees.
        let worktreeRelative = Set(inside.map { String($0.path.dropFirst(repo.count + 1)) })
        var precious: [String] = []
        var preciousCount = 0, otherCount = 0
        func note(_ relative: String) {
            if looksPrecious((relative as NSString).lastPathComponent) {
                preciousCount += 1
                if precious.count < preciousCap { precious.append(relative) }
            }
        }
        let ignored = Git.run(["ls-files", "-o", "-i", "--exclude-standard", "--directory"], in: repo, timeout: 30).lines
        for entry in ignored {
            let relative = entry.hasSuffix("/") ? String(entry.dropLast()) : entry
            let components = relative.split(separator: "/").map(String.init)
            if components.contains(where: ArtifactRules.allNames.contains)
                || ArtifactRules.isCargoTargetVariant(repo + "/" + relative) { continue }
            if worktreeRelative.contains(where: { relative == $0 || relative.hasPrefix($0 + "/") || $0.hasPrefix(relative + "/") }) { continue }
            otherCount += 1
            if entry.hasSuffix("/") {
                // An ignored folder: look inside (bounded) for precious files.
                var seen = 0
                if let e = FileManager.default.enumerator(atPath: repo + "/" + relative) {
                    while let item = e.nextObject() as? String, seen < 2000 {
                        seen += 1
                        let name = (item as NSString).lastPathComponent
                        if ArtifactRules.allNames.contains(name) || name == ".git" { e.skipDescendants(); continue }
                        if e.level > 4 { e.skipDescendants(); continue }
                        note(relative + "/" + item)
                    }
                }
            } else {
                note(relative)
            }
        }
        return .classify(hasRemote: hasRemote, uncommitted: uncommitted, unpushedBranches: unpushed, stashes: stashes,
                         preciousIgnored: precious, preciousIgnoredCount: preciousCount, otherIgnoredCount: otherCount)
    }

    /// Fresh assessment of one project (used before changing its exclusion).
    public static func assess(path: String, config: BalaiConfig = .load()) -> Project? {
        guard Paths.isRealDirectory(path + "/.git") else { return nil }
        let scanner = Scanner(config: config)
        scanner.persist = false
        scanner.processCwds = SystemStats.allWorkingDirectories()
        return scanner.analyzeGit(path)
    }

    // MARK: Exclusion state

    public static func isExcluded(_ path: String) -> Bool { Optimizations.isExcludedFromBackup(path) }

    /// Backup space the exclusion saves: the project minus folders already excluded.
    public static func savedBytes(_ p: Project) -> Int64 {
        let artifacts = p.artifacts + p.worktrees.flatMap(\.artifacts)
        let already = artifacts.filter { isExcluded($0.path) }.reduce(Int64(0)) { $0 + $1.sizeBytes }
        return max(0, p.sizeBytes - already)
    }

    /// Excluded projects that are no longer recoverable: local-only work is not backed up.
    public static func staleExclusions(_ scan: ScanResult) -> [Project] {
        scan.projects.filter { p in
            guard let b = p.backup, b.level != .recoverable else { return false }
            return isExcluded(p.path)
        }
    }

    public struct Refusal: LocalizedError {
        public var message: String
        public var errorDescription: String? { message }
    }

    /// Excludes a project root from Time Machine. Refuses anything not `recoverable`
    /// unless forced, and always refuses `local-only`. Journaled.
    public static func exclude(_ p: Project, force: Bool = false) throws -> String {
        guard p.isGit, let safety = p.backup else { throw Refusal(message: "\(p.name): not a git project") }
        switch safety.level {
        case .localOnly:
            throw Refusal(message: "\(p.name): no remote, Time Machine is its only backup")
        case .partly where !force:
            throw Refusal(message: "\(p.name) has local-only work (\(safety.reasons.joined(separator: "; "))); use --force to exclude anyway")
        default: break
        }
        if isExcluded(p.path) { return "\(p.name) was already excluded" }
        let outcome = journaled(.backupExclude, p) {
            Optimizations.excludeFromBackup(p.path).map { (false, $0) } ?? (true, "excluded")
        }
        guard outcome.ok else { throw Refusal(message: "\(p.name): \(outcome.message)") }
        return "excluded \(p.name) from Time Machine (\(formatBytes(savedBytes(p))))"
    }

    /// Puts a project back into Time Machine backups. Journaled.
    public static func include(path: String) throws -> String {
        let name = (path as NSString).lastPathComponent
        guard isExcluded(path) else { return "\(name) is already backed up" }
        let outcome = journaled(.backupInclude, Project(path: path, isGit: true)) {
            Optimizations.includeInBackup(path).map { (false, $0) } ?? (true, "included")
        }
        guard outcome.ok else { throw Refusal(message: "\(name): \(outcome.message)") }
        return "\(name) is backed up again"
    }

    private static func journaled(_ kind: JournalEntry.Kind, _ p: Project,
                                  _ action: () -> (ok: Bool, message: String)) -> (ok: Bool, message: String) {
        var entry = JournalEntry(id: UUID().uuidString, date: Date(), kind: kind, repo: p.path, branch: nil, tip: nil,
                                 worktreePath: nil, result: "started", note: p.backup.map { $0.level.rawValue })
        Journal.append(entry)
        let outcome = action()
        entry.date = Date()
        entry.result = outcome.ok ? "ok" : "failed: \(outcome.message)"
        Journal.append(entry)
        return outcome
    }
}
