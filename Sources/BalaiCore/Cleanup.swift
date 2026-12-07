import Foundation

/// Something the app proposes to tidy up.
public struct Candidate: Codable, Identifiable, Hashable {
    public enum Kind: String, Codable { case worktree, branch, artifact }
    public enum Confidence: String, Codable {
        /// Nothing is lost: the work is merged or the folder is regenerable.
        case safe
        /// Nothing is deleted from git, but a human should have a look first.
        case review
        /// Regenerable folders inside a worktree that stays: the worktree, its branch and
        /// its uncommitted work are kept. Opt-in, never selected by default.
        case dependencies
    }
    public var id: String
    public var kind: Kind
    public var confidence: Confidence
    public var title: String
    public var detail: String
    public var projectName: String
    public var repoPath: String
    public var path: String
    public var branch: String?
    public var sizeBytes: Int64
    public var deleteBranch = false
    public var forceDeleteBranch = false
    public var isPrunable = false
    // Opt-in folders (`dependencies`): what the filters need.
    public var artifactKind: ArtifactKind?
    public var tool: String?
    /// Modification time of the folder itself.
    public var folderModified: Date?
    /// Last activity of the checkout or worktree that owns the folder.
    public var ownerActivity: Date?
    /// A running process works in the owning checkout (deleting node_modules under a dev server breaks it).
    public var inUse = false
    /// "main checkout" or "worktree <branch>".
    public var owner: String?
    /// Commit the branch (and the worktree's HEAD) pointed to when the scan proposed this item.
    /// Checked again right before cleaning: new commits since the scan mean it is no longer what was proposed.
    public var tip: String?
    /// The checkout this item belongs to or is (a worktree, or the checkout that owns a folder):
    /// where a process started since the scan makes cleaning unsafe.
    public var ownerPath: String?

    public init(id: String, kind: Kind, confidence: Confidence, title: String, detail: String,
                projectName: String, repoPath: String, path: String, branch: String?, sizeBytes: Int64,
                deleteBranch: Bool = false, forceDeleteBranch: Bool = false, isPrunable: Bool = false) {
        self.id = id; self.kind = kind; self.confidence = confidence; self.title = title
        self.detail = detail; self.projectName = projectName; self.repoPath = repoPath
        self.path = path; self.branch = branch; self.sizeBytes = sizeBytes
        self.deleteBranch = deleteBranch; self.forceDeleteBranch = forceDeleteBranch
        self.isPrunable = isPrunable
    }
}

public enum Candidates {
    public static func compute(_ scan: ScanResult, config: BalaiConfig, now: Date = Date()) -> [Candidate] {
        var result: [Candidate] = []
        for p in scan.projects {
            var removedWorktrees = Set<String>()
            for w in p.worktrees {
                let confidence: Candidate.Confidence
                switch w.verdict {
                case .done, .prunable: confidence = .safe
                case .stale, .review: confidence = .review
                case .active, .dirty, .locked: continue
                }
                removedWorktrees.insert(w.path)
                result.append(worktree(w, of: p, confidence: confidence))
            }
            for b in p.branches where b.verdict == .done && b.worktreePath == nil {
                result.append(branch(b, of: p))
            }
            func add(_ artifacts: [Artifact], last: Date?, owner: String) {
                for a in artifacts where a.sizeBytes > 0 {
                    var c = Candidate(
                        id: "artifact:\(a.path)", kind: .artifact, confidence: .safe,
                        title: Paths.tilde(a.path),
                        detail: "\(a.kind.label), project untouched since \(relativeAge(last, now: now))",
                        projectName: p.name, repoPath: p.path, path: a.path, branch: nil, sizeBytes: a.sizeBytes)
                    c.ownerPath = owner; c.ownerActivity = last
                    result.append(c)
                }
            }
            if p.isStale(days: config.staleDays, now: now) { add(p.artifacts, last: p.lastActivity, owner: p.path) }
            for w in p.worktrees where !removedWorktrees.contains(w.path) {
                if let last = w.lastActivity, now.timeIntervalSince(last) > Double(config.staleDays) * 86400 {
                    add(w.artifacts, last: last, owner: w.path)
                }
            }
        }
        let listed = Set(result.map(\.id))
        result += dependencies(scan, now: now).filter { !listed.contains($0.id) }
        return result.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// Removing this worktree (and its branch when the work is done), with what the scan saw.
    public static func worktree(_ w: Worktree, of p: Project, confidence: Candidate.Confidence) -> Candidate {
        var c = Candidate(
            id: "worktree:\(w.path)", kind: .worktree, confidence: confidence,
            title: w.branch ?? w.name, detail: w.reason, projectName: p.name,
            repoPath: p.path, path: w.path, branch: w.branch, sizeBytes: w.sizeBytes,
            deleteBranch: w.verdict == .done && w.branch != nil,
            forceDeleteBranch: w.branchFullyMerged, isPrunable: w.verdict == .prunable)
        c.tip = w.head.isEmpty ? nil : w.head
        c.ownerPath = w.path; c.ownerActivity = w.lastActivity
        return c
    }

    /// Deleting this local branch, with the commit the scan saw.
    public static func branch(_ b: BranchInfo, of p: Project) -> Candidate {
        var c = Candidate(
            id: "branch:\(p.path)#\(b.name)", kind: .branch, confidence: .safe,
            title: b.name, detail: b.reason, projectName: p.name, repoPath: p.path,
            path: p.path, branch: b.name, sizeBytes: 0,
            deleteBranch: true, forceDeleteBranch: b.branchFullyMerged)
        c.tip = b.head.isEmpty ? nil : b.head
        return c
    }

    /// Every dependency and build folder that is not already proposed: main checkouts and
    /// kept worktrees alike. Opt-in (`dependencies`), never preselected.
    public static func dependencies(_ scan: ScanResult, now: Date = Date()) -> [Candidate] {
        var result = scan.projects.flatMap { p in p.artifacts.filter { $0.sizeBytes > 0 }.map { dependency($0, mainOf: p, now: now) } }
        result += worktreeDependencies(scan, now: now)
        return result.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// Dependency and build folders inside worktrees that are kept (not proposed for
    /// removal), whatever their state: deleting them never touches the worktree, its
    /// branch or uncommitted work, only regenerable folders.
    public static func worktreeDependencies(_ scan: ScanResult, only worktrees: Set<String>? = nil, now: Date = Date()) -> [Candidate] {
        var result: [Candidate] = []
        for p in scan.projects {
            for w in p.worktrees where w.verdict != .prunable && (worktrees?.contains(w.path) ?? true) {
                if worktrees == nil, [.done, .stale, .review].contains(w.verdict) { continue }  // the whole worktree is a candidate
                for a in w.artifacts where a.sizeBytes > 0 {
                    result.append(dependency(a, in: w, of: p, now: now))
                }
            }
        }
        return result.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    public static func dependency(_ a: Artifact, in w: Worktree, of p: Project, now: Date = Date()) -> Candidate {
        let state = w.verdict == .active ? "" : ", \(w.verdict.rawValue)"
        var c = Candidate(
            id: "artifact:\(a.path)", kind: .artifact, confidence: .dependencies, title: Paths.tilde(a.path),
            detail: describe(a, owner: "worktree \(w.branch ?? w.name)\(state)", active: w.lastActivity, now: now)
                + "; worktree and branch kept",
            projectName: p.name, repoPath: p.path, path: a.path, branch: w.branch, sizeBytes: a.sizeBytes)
        c.artifactKind = a.kind; c.tool = a.tool; c.folderModified = a.modified
        c.ownerActivity = w.lastActivity; c.inUse = w.processInside ?? false; c.owner = "worktree \(w.branch ?? w.name)"
        c.ownerPath = w.path
        return c
    }

    public static func dependency(_ a: Artifact, mainOf p: Project, now: Date = Date()) -> Candidate {
        var c = Candidate(
            id: "artifact:\(a.path)", kind: .artifact, confidence: .dependencies, title: Paths.tilde(a.path),
            detail: describe(a, owner: "main checkout", active: p.lastActivity, now: now),
            projectName: p.name, repoPath: p.path, path: a.path, branch: nil, sizeBytes: a.sizeBytes)
        c.artifactKind = a.kind; c.tool = a.tool; c.folderModified = a.modified
        c.ownerActivity = p.lastActivity; c.inUse = p.processInside ?? false; c.owner = "main checkout"
        c.ownerPath = p.path
        return c
    }

    static func describe(_ a: Artifact, owner: String, active: Date?, now: Date) -> String {
        [a.kind.label, a.tool, owner, "active \(relativeAge(active, now: now))"].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The quick filters of the opt-in section: kinds, and folders untouched for at least `untouchedDays`.
    public static func filter(_ items: [Candidate], kinds: Set<ArtifactKind>? = nil, untouchedDays: Int? = nil,
                              now: Date = Date()) -> [Candidate] {
        items.filter { c in
            let kindOK = kinds.map { k in c.artifactKind.map(k.contains) ?? false } ?? true
            let ageOK = untouchedDays.map { d in c.folderModified.map { now.timeIntervalSince($0) >= Double(d) * 86400 } ?? false } ?? true
            return kindOK && ageOK
        }
    }

    /// What "Clean everything" takes: all that is safe, plus every opt-in dependency and build folder that no
    /// running process is using. Worktrees that are only worth a look stay for a human to decide.
    public static func everything(_ items: [Candidate]) -> [Candidate] {
        items.filter { $0.confidence == .safe || ($0.confidence == .dependencies && !$0.inUse) }
    }

    /// What "select all shown" takes: never folders under a running process.
    public static func selectable(_ items: [Candidate]) -> [Candidate] { items.filter { !$0.inUse } }
}

public struct CleanOutcome: Codable, Identifiable {
    public var id: String
    public var ok: Bool
    public var freedBytes: Int64
    public var message: String
}

public struct CleanError: LocalizedError {
    public var message: String
    public var errorDescription: String? { message }
}

public enum Cleaner {
    /// Refuses anything that is not a known artifact folder inside the home directory.
    public static func validateArtifact(_ path: String) throws {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        guard std == path, std.hasPrefix(Paths.home + "/") else {
            throw CleanError(message: "refusing to delete outside the home directory: \(path)")
        }
        guard std.dropFirst(Paths.home.count).split(separator: "/").count >= 3 else {
            throw CleanError(message: "refusing to delete a top-level folder: \(path)")
        }
        guard ArtifactRules.isKnownArtifact(std) else {
            throw CleanError(message: "not a known artifact folder: \(path)")
        }
        guard Paths.isRealDirectory(std) else {
            throw CleanError(message: "not a directory: \(path)")
        }
    }

    public static func deleteArtifact(_ path: String) throws {
        try validateArtifact(path)
        try FileManager.default.removeItem(atPath: path)
    }

    /// Never forces: git refuses when the worktree has modified or untracked files.
    /// Journaled (with the worktree's HEAD) before anything happens.
    public static func removeWorktree(repo: String, path: String, prune: Bool, branch: String? = nil) -> (ok: Bool, message: String) {
        let exists = FileManager.default.fileExists(atPath: path)
        let head = exists ? Git.run(["rev-parse", "HEAD"], in: path, timeout: 5).trimmed : ""
        return Journal.record(kind: .worktree, repo: repo, branch: branch, tip: head.isEmpty ? nil : head, worktreePath: path) {
            if prune || !exists {
                let r = Git.run(["worktree", "prune"], in: repo)
                return (r.ok, r.ok ? "pruned" : r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            let r = Git.run(["worktree", "remove", path], in: repo, timeout: 120)
            return (r.ok, r.ok ? "worktree removed" : r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// `force` (`git branch -D`) must only be set when a merged pull request contains the
    /// local tip (squash merges are invisible to `git branch -d`). Ancestry merges use `-d`.
    /// The tip is journaled first, so `balai undo` can recreate the branch.
    public static func deleteBranch(repo: String, name: String, force: Bool) -> (ok: Bool, message: String) {
        let tip = Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(name)"], in: repo, timeout: 5).trimmed
        guard !tip.isEmpty else { return (false, "no branch named \(name)") }
        return Journal.record(kind: .branch, repo: repo, branch: name, tip: tip, worktreePath: nil) {
            var r = Git.run(["branch", "-d", name], in: repo)
            if !r.ok && force { r = Git.run(["branch", "-D", name], in: repo) }
            return (r.ok, r.ok ? "branch \(name) deleted" : r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// Why a folder we own cannot be emptied: something inside belongs to another user, typically
    /// root after a `sudo` build or install. Returns what it is and the command that removes it.
    static func foreignOwnerHint(_ path: String) -> String? {
        let r = Shell.run("/usr/bin/find", [path, "!", "-user", "\(getuid())", "-print", "-quit"], timeout: 60)
        let found = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !found.isEmpty else { return nil }
        let owner = (try? FileManager.default.attributesOfItem(atPath: found))?[.ownerAccountName] as? String ?? "another user"
        let quoted = "'" + found.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "\(Paths.tilde(found)) belongs to \(owner), so it was kept. Remove it with: sudo rm -rf \(quoted)"
    }

    /// Cleans one candidate and adds what it freed to the running total. First checks that nothing
    /// changed since the scan that proposed it (`Recheck`); if something did, nothing is touched.
    /// Share one `Recheck` across a batch so running processes are listed once, not per item.
    public static func clean(_ c: Candidate, recheck: Recheck = Recheck()) -> CleanOutcome {
        if let problem = recheck.problem(with: c) {
            return CleanOutcome(id: c.id, ok: false, freedBytes: 0, message: "kept, \(problem) since the scan; rescan to see it again")
        }
        return Tally.counting(perform(c))
    }

    private static func perform(_ c: Candidate) -> CleanOutcome {
        switch c.kind {
        case .artifact:
            do {
                try deleteArtifact(c.path)
                return CleanOutcome(id: c.id, ok: true, freedBytes: c.sizeBytes, message: "deleted")
            } catch {
                // A deletion that stops halfway has still emptied most of the folder: report what went.
                let left = Paths.isRealDirectory(c.path) ? Paths.diskUsage(c.path) : c.sizeBytes
                return CleanOutcome(id: c.id, ok: false, freedBytes: max(0, c.sizeBytes - left),
                                    message: foreignOwnerHint(c.path) ?? error.localizedDescription)
            }
        case .worktree:
            let removal = removeWorktree(repo: c.repoPath, path: c.path, prune: c.isPrunable, branch: c.branch)
            guard removal.ok else { return CleanOutcome(id: c.id, ok: false, freedBytes: 0, message: removal.message) }
            var message = removal.message
            if c.deleteBranch, let branch = c.branch {
                let b = deleteBranch(repo: c.repoPath, name: branch, force: c.forceDeleteBranch)
                message += b.ok ? ", \(b.message)" : ", branch kept (\(b.message))"
            }
            return CleanOutcome(id: c.id, ok: true, freedBytes: c.sizeBytes, message: message)
        case .branch:
            guard let branch = c.branch else { return CleanOutcome(id: c.id, ok: false, freedBytes: 0, message: "no branch") }
            let b = deleteBranch(repo: c.repoPath, name: branch, force: c.forceDeleteBranch)
            return CleanOutcome(id: c.id, ok: b.ok, freedBytes: 0, message: b.message)
        }
    }
}

/// What can change between a scan and a clean, checked right before acting: the app may clean from a
/// scan made hours ago, while a coding agent kept working. Verdicts are not recomputed (that takes the
/// whole scan); instead anything that moved since the scan sends the item back for a fresh one:
/// - a worktree or branch whose commit is not the one the scan saw (`git branch -D` would drop the new
///   commits);
/// - a worktree worked in since the scan (commit, index, HEAD or reflog newer than the scan saw);
/// - a process that started inside the worktree, or inside the checkout that owns a folder, when the
///   scan saw none (deleting `node_modules` under a dev server breaks it).
/// Items without what the scan saw (`tip`, `ownerPath`, `ownerActivity`) skip that check.
public final class Recheck {
    private let listWorkingDirectories: () -> [String]
    private let maxAge: TimeInterval
    private var cwds: [String] = []
    private var listed: Date?
    private let lock = NSLock()

    /// `maxAge`: how long one listing of the running processes' working directories is reused.
    public init(maxAge: TimeInterval = 10, workingDirectories: @escaping () -> [String] = SystemStats.allWorkingDirectories) {
        self.listWorkingDirectories = workingDirectories
        self.maxAge = maxAge
    }

    /// Why the candidate must not be cleaned now, or nil when it still is what the scan saw.
    public func problem(with c: Candidate) -> String? {
        switch c.kind {
        case .worktree:
            guard !c.isPrunable, Paths.isRealDirectory(c.path) else { return nil }  // only git metadata left
            if hasProcess(inside: c.path) { return "a running process works in it" }
            if let tip = c.tip, Git.run(["rev-parse", "HEAD"], in: c.path, timeout: 5).trimmed != tip {
                return "it has new commits"
            }
            if let seen = c.ownerActivity, let last = Recheck.worktreeActivity(c.path), last > seen.addingTimeInterval(1) {
                return "it was worked on"
            }
            if c.deleteBranch, let branch = c.branch, let problem = branchMoved(branch, repo: c.repoPath, tip: c.tip) {
                return problem
            }
        case .branch:
            if let branch = c.branch, let problem = branchMoved(branch, repo: c.repoPath, tip: c.tip) { return problem }
        case .artifact:
            if let owner = c.ownerPath, !c.inUse, hasProcess(inside: owner) {
                return "a running process now works in \(Paths.tilde(owner))"
            }
        }
        return nil
    }

    private func branchMoved(_ name: String, repo: String, tip: String?) -> String? {
        guard let tip else { return nil }
        let now = Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(name)"], in: repo, timeout: 5).trimmed
        // A branch that is gone is reported by the deletion itself.
        return now.isEmpty || now == tip ? nil : "branch \(name) has new commits"
    }

    /// A process works in `dir`, outside the linked worktrees nested in it (an agent's worktree under
    /// `.claude/worktrees/` is not the main checkout), as the scan counts it.
    func hasProcess(inside dir: String) -> Bool {
        let inside = workingDirectories().filter { $0 == dir || $0.hasPrefix(dir + "/") }
        guard !inside.isEmpty else { return false }
        let nested = Git.parseWorktrees(Git.run(["worktree", "list", "--porcelain"], in: dir, timeout: 5).stdout)
            .map(\.path).filter { $0.hasPrefix(dir + "/") }
        return inside.contains { cwd in !nested.contains { cwd == $0 || cwd.hasPrefix($0 + "/") } }
    }

    private func workingDirectories() -> [String] {
        lock.lock(); defer { lock.unlock() }
        if let listed, Date().timeIntervalSince(listed) < maxAge { return cwds }
        cwds = listWorkingDirectories()
        listed = Date()
        return cwds
    }

    /// Last activity of a worktree, as the scan measures it.
    static func worktreeActivity(_ path: String) -> Date? {
        let ts = Git.run(["log", "-1", "--format=%ct"], in: path, timeout: 5).trimmed
        return Scanner.activity(gitDir: Git.gitDir(for: path), commit: TimeInterval(ts).map { Date(timeIntervalSince1970: $0) })
    }
}
