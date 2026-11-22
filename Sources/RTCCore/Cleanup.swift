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
    public static func compute(_ scan: ScanResult, config: RTCConfig, now: Date = Date()) -> [Candidate] {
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
                result.append(Candidate(
                    id: "worktree:\(w.path)", kind: .worktree, confidence: confidence,
                    title: w.branch ?? w.name, detail: w.reason, projectName: p.name,
                    repoPath: p.path, path: w.path, branch: w.branch, sizeBytes: w.sizeBytes,
                    deleteBranch: w.verdict == .done && w.branch != nil,
                    forceDeleteBranch: w.branchFullyMerged, isPrunable: w.verdict == .prunable))
            }
            for b in p.branches where b.verdict == .done && b.worktreePath == nil {
                result.append(Candidate(
                    id: "branch:\(p.path)#\(b.name)", kind: .branch, confidence: .safe,
                    title: b.name, detail: b.reason, projectName: p.name, repoPath: p.path,
                    path: p.path, branch: b.name, sizeBytes: 0,
                    deleteBranch: true, forceDeleteBranch: b.branchFullyMerged))
            }
            func add(_ artifacts: [Artifact], last: Date?) {
                for a in artifacts where a.sizeBytes > 0 {
                    result.append(Candidate(
                        id: "artifact:\(a.path)", kind: .artifact, confidence: .safe,
                        title: Paths.tilde(a.path),
                        detail: "\(a.kind.label), project untouched since \(relativeAge(last, now: now))",
                        projectName: p.name, repoPath: p.path, path: a.path, branch: nil, sizeBytes: a.sizeBytes))
                }
            }
            if p.isStale(days: config.staleDays, now: now) { add(p.artifacts, last: p.lastActivity) }
            for w in p.worktrees where !removedWorktrees.contains(w.path) {
                if let last = w.lastActivity, now.timeIntervalSince(last) > Double(config.staleDays) * 86400 {
                    add(w.artifacts, last: last)
                }
            }
        }
        let listed = Set(result.map(\.id))
        result += worktreeDependencies(scan).filter { !listed.contains($0.id) }
        return result.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// Dependency and build folders inside worktrees that are kept (not proposed for
    /// removal), whatever their state: deleting them never touches the worktree, its
    /// branch or uncommitted work, only regenerable folders.
    public static func worktreeDependencies(_ scan: ScanResult, only worktrees: Set<String>? = nil) -> [Candidate] {
        var result: [Candidate] = []
        for p in scan.projects {
            for w in p.worktrees where w.verdict != .prunable && (worktrees?.contains(w.path) ?? true) {
                if worktrees == nil, [.done, .stale, .review].contains(w.verdict) { continue }  // the whole worktree is a candidate
                for a in w.artifacts where a.sizeBytes > 0 {
                    result.append(dependency(a, in: w, of: p))
                }
            }
        }
        return result.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    public static func dependency(_ a: Artifact, in w: Worktree, of p: Project) -> Candidate {
        let state = w.verdict == .active ? "" : ", \(w.verdict.rawValue)"
        return Candidate(
            id: "artifact:\(a.path)", kind: .artifact, confidence: .dependencies, title: Paths.tilde(a.path),
            detail: "\(a.kind.label) in worktree \(w.branch ?? w.name)\(state); worktree and branch kept",
            projectName: p.name, repoPath: p.path, path: a.path, branch: w.branch, sizeBytes: a.sizeBytes)
    }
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
        guard ArtifactRules.allNames.contains((std as NSString).lastPathComponent) else {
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
    /// The tip is journaled first, so `rtc undo` can recreate the branch.
    public static func deleteBranch(repo: String, name: String, force: Bool) -> (ok: Bool, message: String) {
        let tip = Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(name)"], in: repo, timeout: 5).trimmed
        guard !tip.isEmpty else { return (false, "no branch named \(name)") }
        return Journal.record(kind: .branch, repo: repo, branch: name, tip: tip, worktreePath: nil) {
            var r = Git.run(["branch", "-d", name], in: repo)
            if !r.ok && force { r = Git.run(["branch", "-D", name], in: repo) }
            return (r.ok, r.ok ? "branch \(name) deleted" : r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    public static func clean(_ c: Candidate) -> CleanOutcome {
        switch c.kind {
        case .artifact:
            do {
                try deleteArtifact(c.path)
                return CleanOutcome(id: c.id, ok: true, freedBytes: c.sizeBytes, message: "deleted")
            } catch {
                return CleanOutcome(id: c.id, ok: false, freedBytes: 0, message: error.localizedDescription)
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
