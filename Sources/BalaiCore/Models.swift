import Foundation

public enum ArtifactKind: String, Codable {
    case deps, build, cache, venv
    public var label: String {
        switch self {
        case .deps: return "dependencies"
        case .build: return "build output"
        case .cache: return "cache"
        case .venv: return "virtualenv"
        }
    }
}

/// A regenerable directory inside a project (node_modules, target, .venv, ...).
public struct Artifact: Codable, Identifiable, Hashable {
    public var path: String
    public var kind: ArtifactKind
    public var tool: String
    public var sizeBytes: Int64 = 0
    /// Modification time of the folder itself, read when it is measured.
    public var modified: Date?
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
}

public struct PullRequest: Codable, Hashable {
    public var number: Int
    public var title: String
    public var state: String  // OPEN, MERGED, CLOSED
    public var url: String
    public var headOid: String
}

public enum Verdict: String, Codable {
    /// Work is merged; safe to remove the worktree and delete the branch.
    case done
    /// Clean but untouched for a long time.
    case stale
    case active
    /// Has uncommitted changes; never touched automatically.
    case dirty
    case locked
    /// The worktree folder is gone, only git metadata remains.
    case prunable
    /// Probably finished, but could not be proven (remote branch deleted, PR closed).
    case review
}

public struct Worktree: Codable, Identifiable, Hashable {
    public var path: String
    public var branch: String?
    public var head: String
    public var isLocked = false
    public var dirtyFiles = 0
    public var lastActivity: Date?
    public var sizeBytes: Int64 = 0
    public var artifacts: [Artifact] = []
    public var pr: PullRequest?
    public var verdict: Verdict = .active
    public var reason = ""
    /// PR is merged and the local tip is contained in it, so `git branch -D` loses nothing.
    public var branchFullyMerged = false
    /// A running process has its working directory inside the worktree.
    public var processInside: Bool?
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    public var isAgentWorktree: Bool {
        ["/.claude/worktrees/", "/.cursor/worktrees/", "/.codex/worktrees/", "/conductor/"]
            .contains { path.contains($0) }
    }
    public var artifactBytes: Int64 { artifacts.reduce(0) { $0 + $1.sizeBytes } }
}

public struct BranchInfo: Codable, Identifiable, Hashable {
    public var name: String
    public var head: String
    public var lastCommit: Date?
    public var upstream: String?
    public var upstreamGone = false
    public var ahead = 0
    public var mergedIntoDefault = false
    public var worktreePath: String?
    public var pr: PullRequest?
    public var verdict: Verdict = .active
    public var reason = ""
    public var branchFullyMerged = false
    public var id: String { name }
}

public struct Project: Codable, Identifiable, Hashable {
    public var path: String
    public var isGit: Bool
    public var remoteURL: String?
    public var defaultBranch: String?
    public var currentBranch: String?
    public var dirtyFiles = 0
    public var lastActivity: Date?
    public var sizeBytes: Int64 = 0
    public var stacks: [String] = []
    public var artifacts: [Artifact] = []
    /// Linked worktrees (the main checkout is the project itself).
    public var worktrees: [Worktree] = []
    /// Local branches other than the default one.
    public var branches: [BranchInfo] = []
    /// Could this project be cloned back from its remote without losing anything? Git projects only.
    public var backup: BackupSafety?
    /// A running process works in the main checkout (outside its linked worktrees).
    public var processInside: Bool?
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    public var artifactBytes: Int64 {
        artifacts.reduce(0) { $0 + $1.sizeBytes } + worktrees.reduce(0) { $0 + $1.artifactBytes }
    }
    public var worktreeBytes: Int64 { worktrees.reduce(0) { $0 + $1.sizeBytes } }

    public func isStale(days: Int, now: Date = Date()) -> Bool {
        guard let lastActivity else { return false }
        return now.timeIntervalSince(lastActivity) > Double(days) * 86400
    }
}

public struct ScanResult: Codable {
    public var date: Date
    public var roots: [String]
    public var projects: [Project]
    public var duration: TimeInterval
    public var gitHubChecked: Bool

    public var totalArtifactBytes: Int64 { projects.reduce(0) { $0 + $1.artifactBytes } }
}

public enum ScanStore {
    static var url: URL { URL(fileURLWithPath: Paths.cacheDir + "/last-scan.json") }

    public static func load() -> ScanResult? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ScanResult.self, from: data)
    }

    public static func save(_ scan: ScanResult) {
        try? FileManager.default.createDirectory(atPath: Paths.cacheDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(scan) { try? data.write(to: url, options: .atomic) }
    }
}

public struct BalaiConfig: Codable, Equatable {
    public var roots: [String]
    /// Projects and worktrees untouched for this long are considered stale.
    public var staleDays: Int
    public var minFreeDiskGB: Int
    public var maxLoadPerCore: Double
    public var maxAgentSessions: Int
    /// Ask `gh` for pull request state (detects squash merges).
    public var useGitHub: Bool
    /// Keep obvious things tidy automatically (see `AutoTidy`). Off by default.
    public var autoTidy: Bool
    public var autoTidyIntervalHours: Int
    public var autoTidyArtifacts: Bool
    public var autoTidyWorktrees: Bool
    public var autoTidyDocker: Bool

    public init() { self.init(defaultsOnly: false) }

    init(defaultsOnly: Bool) {
        roots = defaultsOnly ? [] : BalaiConfig.defaultRoots()
        staleDays = 30
        minFreeDiskGB = 20
        maxLoadPerCore = 1.5
        maxAgentSessions = 4
        useGitHub = true
        autoTidy = false
        autoTidyIntervalHours = 24
        autoTidyArtifacts = true
        autoTidyWorktrees = true
        autoTidyDocker = true
    }

    public init(from decoder: Decoder) throws {
        let d = BalaiConfig()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        roots = try c.decodeIfPresent([String].self, forKey: .roots) ?? d.roots
        staleDays = try c.decodeIfPresent(Int.self, forKey: .staleDays) ?? d.staleDays
        minFreeDiskGB = try c.decodeIfPresent(Int.self, forKey: .minFreeDiskGB) ?? d.minFreeDiskGB
        maxLoadPerCore = try c.decodeIfPresent(Double.self, forKey: .maxLoadPerCore) ?? d.maxLoadPerCore
        maxAgentSessions = try c.decodeIfPresent(Int.self, forKey: .maxAgentSessions) ?? d.maxAgentSessions
        useGitHub = try c.decodeIfPresent(Bool.self, forKey: .useGitHub) ?? d.useGitHub
        autoTidy = try c.decodeIfPresent(Bool.self, forKey: .autoTidy) ?? d.autoTidy
        autoTidyIntervalHours = try c.decodeIfPresent(Int.self, forKey: .autoTidyIntervalHours) ?? d.autoTidyIntervalHours
        autoTidyArtifacts = try c.decodeIfPresent(Bool.self, forKey: .autoTidyArtifacts) ?? d.autoTidyArtifacts
        autoTidyWorktrees = try c.decodeIfPresent(Bool.self, forKey: .autoTidyWorktrees) ?? d.autoTidyWorktrees
        autoTidyDocker = try c.decodeIfPresent(Bool.self, forKey: .autoTidyDocker) ?? d.autoTidyDocker
    }

    public static var url: URL { URL(fileURLWithPath: Paths.configDir + "/config.json") }

    /// Defaults with fictional roots, for demo mode (nothing read from disk).
    public static var demo: BalaiConfig {
        var c = BalaiConfig(defaultsOnly: true)
        c.roots = ["~/Code"]
        c.minFreeDiskGB = 80
        return c
    }

    public static func defaultRoots() -> [String] {
        let names = ["Projects", "Developer", "dev", "Dev", "code", "Code", "src", "work", "Work",
                     "workspace", "repos", "git", "Sites", "go/src"]
        var seen = Set<String>()  // the default volume is case-insensitive
        let found = names.filter {
            Paths.isRealDirectory("\(Paths.home)/\($0)") && seen.insert($0.lowercased()).inserted
        }.map { "~/\($0)" }
        return found.isEmpty ? ["~"] : found
    }

    public static func load() -> BalaiConfig {
        guard let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(BalaiConfig.self, from: data) else { return BalaiConfig() }
        return config
    }

    public func save() {
        try? FileManager.default.createDirectory(atPath: Paths.configDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) { try? data.write(to: BalaiConfig.url, options: .atomic) }
    }
}
