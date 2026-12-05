import Foundation

struct RawWorktree {
    var path = ""
    var head = ""
    var branch: String?
    var isLocked = false
    var isPrunable = false
    var isBare = false
}

enum Git {
    static func run(_ args: [String], in dir: String, timeout: TimeInterval = 20) -> ShellResult {
        Shell.run("git", ["-C", dir] + args, timeout: timeout)
    }

    /// Parses `git worktree list --porcelain`. The first entry is the main checkout.
    static func parseWorktrees(_ output: String) -> [RawWorktree] {
        var result: [RawWorktree] = []
        var current: RawWorktree?
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty {
                if let c = current { result.append(c) }
                current = nil
                continue
            }
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            let value = parts.count > 1 ? parts[1] : ""
            switch parts[0] {
            case "worktree": current = RawWorktree(path: value)
            case "HEAD": current?.head = value
            case "branch": current?.branch = value.replacingOccurrences(of: "refs/heads/", with: "")
            case "locked": current?.isLocked = true
            case "prunable": current?.isPrunable = true
            case "bare": current?.isBare = true
            default: break
            }
        }
        if let c = current { result.append(c) }
        return result
    }

    /// For a directory whose `.git` is a file: returns the main repository if it
    /// is a linked worktree, nil for submodules and anything unexpected.
    static func mainRepository(forLinked dir: String) -> String? {
        let r = run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: dir, timeout: 5)
        guard r.ok else { return nil }
        let common = r.trimmed
        guard (common as NSString).lastPathComponent == ".git" else { return nil }
        return (common as NSString).deletingLastPathComponent
    }

    /// The per-worktree git directory (holds HEAD and index).
    static func gitDir(for worktree: String) -> String {
        let dotGit = worktree + "/.git"
        if Paths.isRealDirectory(dotGit) { return dotGit }
        guard let text = try? String(contentsOfFile: dotGit, encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return dotGit }
        let target = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        return target.hasPrefix("/") ? target : worktree + "/" + target
    }

    static func defaultBranch(in dir: String, fallback: String?) -> String? {
        let r = run(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], in: dir, timeout: 5)
        if r.ok, r.trimmed.hasPrefix("origin/") { return String(r.trimmed.dropFirst("origin/".count)) }
        for name in ["main", "master", "develop", "trunk"]
        where run(["show-ref", "--verify", "--quiet", "refs/heads/\(name)"], in: dir, timeout: 5).ok {
            return name
        }
        return fallback
    }

    static func dirtyCount(in dir: String) -> Int {
        run(["status", "--porcelain"], in: dir, timeout: 30).lines.count
    }

    static func isAncestor(_ a: String, of b: String, in dir: String) -> Bool {
        run(["merge-base", "--is-ancestor", a, b], in: dir, timeout: 5).ok
    }

    /// True when the branch tip sits on the first-parent history of `base`: the
    /// branch was created from it and never received a commit of its own. Such a
    /// branch looks "merged" by ancestry although no work was ever done on it.
    /// (A fast-forward merge looks the same; either way it holds nothing unique.)
    static func hasNoOwnCommits(tip: String, base: String, in dir: String) -> Bool {
        run(["rev-list", "--first-parent", "-n", "3000", base], in: dir, timeout: 10).lines.contains(tip)
    }

    static func pullRequests(in dir: String) -> [String: PullRequest]? {
        let r = Shell.run(
            "gh", ["pr", "list", "--state", "all", "--limit", "200", "--json",
                   "number,title,state,headRefName,url,headRefOid"],
            cwd: dir, timeout: 20)
        guard r.ok, let data = r.stdout.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var byBranch: [String: PullRequest] = [:]
        // gh lists newest first; keep the newest, but let a merged PR win.
        for item in list {
            guard let branch = item["headRefName"] as? String, let number = item["number"] as? Int else { continue }
            let pr = PullRequest(
                number: number, title: item["title"] as? String ?? "",
                state: item["state"] as? String ?? "", url: item["url"] as? String ?? "",
                headOid: item["headRefOid"] as? String ?? "")
            if let existing = byBranch[branch], !(existing.state != "MERGED" && pr.state == "MERGED") { continue }
            byBranch[branch] = pr
        }
        return byBranch
    }
}

public struct VerdictInput {
    public var dirtyFiles = 0
    public var isLocked = false
    public var isPrunable = false
    public var branch: String?
    public var defaultBranch: String?
    public var pr: PullRequest?
    /// The local tip equals the PR head or is an ancestor of it.
    public var tipInPR = false
    public var mergedIntoDefault = false
    /// The branch never diverged from the default branch.
    public var hasNoOwnCommits = false
    /// The branch had an upstream whose remote branch no longer exists (`[gone]`).
    public var upstreamGone = false
    /// A running process has its working directory inside the worktree.
    public var processInside = false
    /// For a branch without its own linked worktree: checked out somewhere (main checkout included).
    public var checkedOut: String?
    public var lastActivity: Date?
    public var staleDays = 30
    public init() {}
}

public struct VerdictOutput: Equatable {
    public var verdict: Verdict
    public var reason: String
    /// Merge proven by a merged pull request containing the local tip: only then may
    /// `git branch -D` be used. Ancestry merges are deleted with `-d` only.
    public var branchFullyMerged = false
}

/// Anything touched more recently than this is active, whatever its merge state.
public let recentActivityWindow: TimeInterval = 48 * 3600

/// Decides whether a worktree or branch is finished. Kept pure so it can be tested.
///
/// `done` (the branch may be deleted) needs both a proof of merge (merged PR containing
/// the local tip, or ancestry merge with commits of its own) and a proof of abandonment
/// (the remote branch is gone). Everything that is merged but not provably abandoned is
/// `review`: the worktree folder may be offered, the branch is kept.
public func decideVerdict(_ i: VerdictInput, now: Date = Date()) -> VerdictOutput {
    if i.isPrunable { return .init(verdict: .prunable, reason: "folder is gone, only git metadata is left") }
    if i.isLocked { return .init(verdict: .locked, reason: "locked, probably in use by an agent") }
    if i.dirtyFiles > 0 {
        return .init(verdict: .dirty, reason: "\(i.dirtyFiles) uncommitted file\(i.dirtyFiles == 1 ? "" : "s")")
    }
    if i.processInside { return .init(verdict: .active, reason: "a running process works in it") }
    if let place = i.checkedOut { return .init(verdict: .active, reason: "checked out in \(Paths.tilde(place))") }
    let age = i.lastActivity.map { now.timeIntervalSince($0) }
    if let age, age < recentActivityWindow {
        let fresh = i.mergedIntoDefault && i.hasNoOwnCommits && i.pr == nil
        return .init(verdict: .active, reason: fresh ? "no commits yet" : "active in the last 48 hours")
    }
    let old = age.map { $0 > Double(i.staleDays) * 86400 } ?? false
    let staleReason = "no activity since \(relativeAge(i.lastActivity, now: now))"
    guard let branch = i.branch, branch != i.defaultBranch else {
        return old ? .init(verdict: .stale, reason: staleReason) : .init(verdict: .active, reason: "")
    }
    let base = i.defaultBranch ?? "the default branch"
    let remote = i.upstreamGone ? "remote branch deleted" : "remote branch still exists or was never pushed"

    if let pr = i.pr, pr.state == "MERGED" {
        guard i.tipInPR else {
            return .init(verdict: .review, reason: "PR #\(pr.number) merged, but there are newer local commits")
        }
        return i.upstreamGone
            ? .init(verdict: .done, reason: "PR #\(pr.number) merged, \(remote)", branchFullyMerged: true)
            : .init(verdict: .review, reason: "PR #\(pr.number) merged, but the \(remote)")
    }
    if i.mergedIntoDefault {
        if i.hasNoOwnCommits { return .init(verdict: .review, reason: "never used: no commits, no changes") }
        return i.upstreamGone
            ? .init(verdict: .done, reason: "merged into \(base), \(remote)")
            : .init(verdict: .review, reason: "merged into \(base), but the \(remote)")
    }
    if let pr = i.pr, pr.state == "CLOSED" {
        return .init(verdict: .review, reason: "PR #\(pr.number) closed without merging")
    }
    if i.upstreamGone { return .init(verdict: .review, reason: "remote branch was deleted, merge not proven") }
    if old { return .init(verdict: .stale, reason: staleReason) }
    if let pr = i.pr, pr.state == "OPEN" { return .init(verdict: .active, reason: "PR #\(pr.number) open") }
    return .init(verdict: .active, reason: "")
}
