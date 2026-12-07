import Foundation

func parallelMap<T, R>(_ items: [T], concurrency: Int, _ work: @escaping (T) -> R) -> [R] {
    guard !items.isEmpty else { return [] }
    var results = [R?](repeating: nil, count: items.count)
    let lock = NSLock()
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = concurrency
    queue.qualityOfService = .utility
    for (index, item) in items.enumerated() {
        queue.addOperation {
            let r = work(item)
            lock.lock(); results[index] = r; lock.unlock()
        }
    }
    queue.waitUntilAllOperationsAreFinished()
    return results.map { $0! }
}

public enum ArtifactRules {
    /// Names that are always regenerable.
    static let definite: [String: (ArtifactKind, String)] = [
        "node_modules": (.deps, "node"),
        ".next": (.build, "next"), ".nuxt": (.build, "nuxt"), ".svelte-kit": (.build, "svelte"),
        ".angular": (.cache, "angular"), ".expo": (.cache, "expo"),
        ".turbo": (.cache, "turbo"), ".parcel-cache": (.cache, "parcel"),
        ".dart_tool": (.cache, "dart"), "DerivedData": (.build, "xcode"),
        ".mypy_cache": (.cache, "python"), ".ruff_cache": (.cache, "python"),
        ".pytest_cache": (.cache, "python"), ".tox": (.venv, "python"), ".nox": (.venv, "python"),
        ".zig-cache": (.cache, "zig"), "zig-cache": (.cache, "zig"), "zig-out": (.build, "zig"),
        ".stack-work": (.build, "haskell"), "dist-newstyle": (.build, "haskell"),
        "elm-stuff": (.deps, "elm"), ".gradle": (.cache, "gradle"), ".nyc_output": (.cache, "node"),
        ".swc": (.cache, "swc"), ".docusaurus": (.build, "docusaurus"), ".astro": (.build, "astro"),
        ".pnpm-store": (.deps, "pnpm"),
    ]

    /// Names that are artifacts only next to (or containing) a marker file.
    static let conditional: [String: [(marker: String, inside: Bool, kind: ArtifactKind, tool: String)]] = [
        "target": [("Cargo.toml", false, .build, "cargo"), ("CACHEDIR.TAG", true, .build, "cargo"),
                   ("pom.xml", false, .build, "maven")],
        ".venv": [("pyvenv.cfg", true, .venv, "python")],
        "venv": [("pyvenv.cfg", true, .venv, "python")],
        "env": [("pyvenv.cfg", true, .venv, "python")],
        ".build": [("Package.swift", false, .build, "swift")],
        "Pods": [("Podfile", false, .deps, "cocoapods")],
        "_build": [("mix.exs", false, .build, "elixir")],
        "build": [("build.gradle", false, .build, "gradle"), ("build.gradle.kts", false, .build, "gradle"),
                  ("CMakeCache.txt", true, .build, "cmake")],
    ]

    /// Ambiguous names: artifacts only when git ignores them.
    static let ifIgnored: Set<String> = [
        "dist", "build", "out", "coverage", ".cache", ".output", ".vite",
        "storybook-static", "test-results", "playwright-report",
    ]

    public static var allNames: Set<String> {
        Set(definite.keys).union(conditional.keys).union(ifIgnored)
    }

    /// Extra Cargo target directories (`target-sanitize-address`, `target-llvm-cov`...): Cargo
    /// marks every target directory with a CACHEDIR.TAG file.
    static func isCargoTargetVariant(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return name.hasPrefix("target") && FileManager.default.fileExists(atPath: path + "/CACHEDIR.TAG")
    }

    /// Names (or Cargo target variants) that deletion accepts.
    public static func isKnownArtifact(_ path: String) -> Bool {
        allNames.contains((path as NSString).lastPathComponent) || isCargoTargetVariant(path)
    }

    static func classify(name: String, parent: String, isIgnored: (String) -> Bool) -> (ArtifactKind, String)? {
        if let hit = definite[name] { return hit }
        let fm = FileManager.default
        let path = parent + "/" + name
        for rule in conditional[name] ?? [] {
            let marker = rule.inside ? path + "/" + rule.marker : parent + "/" + rule.marker
            if fm.fileExists(atPath: marker) { return (rule.kind, rule.tool) }
        }
        // Ambiguous names count only when ignored in a tracked tree: inside an ignored parent
        // (a downloaded WordPress core, vendor/, a checked-out SDK) `dist` or `build` is not build output.
        if ifIgnored.contains(name), isIgnored(path), !isIgnored(parent) { return (.build, "") }
        if name.hasPrefix("target"), isCargoTargetVariant(path), fm.fileExists(atPath: parent + "/Cargo.toml"), isIgnored(path) {
            return (.build, "cargo")
        }
        return nil
    }

    /// Finds artifact directories below `root` without descending into them.
    static func find(in root: String, isGit: Bool, excluding: Set<String> = [], maxDepth: Int = 5) -> [Artifact] {
        var found: [Artifact] = []
        let fm = FileManager.default
        let isIgnored: (String) -> Bool = { path in
            isGit && path != root && Git.run(["check-ignore", "-q", path], in: root, timeout: 5).ok
        }
        func walk(_ dir: String, depth: Int) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in names where name != ".git" {
                let path = dir + "/" + name
                guard Paths.isRealDirectory(path), !excluding.contains(path) else { continue }
                if let (kind, tool) = classify(name: name, parent: dir, isIgnored: isIgnored) {
                    found.append(Artifact(path: path, kind: kind, tool: tool))
                } else if !name.hasPrefix("."), depth < maxDepth {
                    walk(path, depth: depth + 1)
                }
            }
        }
        walk(root, depth: 0)
        // Report each tree once, at its highest regenerable level.
        return found.filter { a in !found.contains { $0.path != a.path && a.path.hasPrefix($0.path + "/") } }
    }
}

public final class Scanner {
    public var config: BalaiConfig
    public var progress: (String) -> Void = { _ in }

    static let markers: [(file: String, stack: String)] = [
        ("package.json", "node"), ("Cargo.toml", "rust"), ("pyproject.toml", "python"),
        ("requirements.txt", "python"), ("go.mod", "go"), ("Package.swift", "swift"),
        ("Gemfile", "ruby"), ("pom.xml", "java"), ("build.gradle", "java"),
        ("build.gradle.kts", "kotlin"), ("composer.json", "php"), ("mix.exs", "elixir"),
        ("pubspec.yaml", "dart"), ("CMakeLists.txt", "c/c++"), ("build.zig", "zig"),
        ("Dockerfile", "docker"),
    ]
    static let skippedNames: Set<String> = [
        "Library", "Applications", "Pictures", "Music", "Movies", "Public", "OrbStack",
        "node_modules", "target", "vendor", "Pods",
    ]
    static let maxDiscoveryDepth = 5

    public init(config: BalaiConfig = .load()) { self.config = config }

    /// Saves the result as the last scan (the app and the CLI read it). Tests turn it off.
    public var persist = true

    /// Working directories of running processes, read once per scan.
    var processCwds: [String] = []

    func hasProcess(inside dir: String) -> Bool {
        processCwds.contains { $0 == dir || $0.hasPrefix(dir + "/") }
    }

    // MARK: Discovery

    func discover() -> [(path: String, isGit: Bool)] {
        var found: [(String, Bool)] = []
        var seen = Set<String>()
        let fm = FileManager.default
        func add(_ path: String, _ isGit: Bool) {
            if seen.insert(path).inserted { found.append((path, isGit)) }
        }
        func walk(_ dir: String, depth: Int) {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dir + "/.git", isDirectory: &isDir) {
                if isDir.boolValue {
                    add(dir, true)
                } else {
                    // Linked worktree: report its main repository instead.
                    add(Git.mainRepository(forLinked: dir) ?? dir, true)
                }
                return
            }
            if depth > 0, Scanner.markers.contains(where: { fm.fileExists(atPath: dir + "/" + $0.file) }) {
                add(dir, false)
                return
            }
            guard depth < Scanner.maxDiscoveryDepth, let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in names.sorted()
            where !name.hasPrefix(".") && !Scanner.skippedNames.contains(name) && !name.hasSuffix(".app") {
                let path = dir + "/" + name
                if Paths.isRealDirectory(path) { walk(path, depth: depth + 1) }
            }
        }
        for root in config.roots {
            let path = URL(fileURLWithPath: Paths.expand(root)).standardizedFileURL.path
            if Paths.isRealDirectory(path) { walk(path, depth: 0) }
        }
        return found
    }

    // MARK: Analysis

    func stacks(at path: String) -> [String] {
        var result: [String] = []
        for marker in Scanner.markers
        where !result.contains(marker.stack) && FileManager.default.fileExists(atPath: path + "/" + marker.file) {
            result.append(marker.stack)
        }
        return result
    }

    static func activity(gitDir: String, commit: Date?) -> Date? {
        ([commit] + ["index", "HEAD", "logs/HEAD"].map { Paths.mtime(gitDir + "/" + $0) })
            .compactMap { $0 }.max()
    }

    func analyzePlain(_ path: String) -> Project {
        var p = Project(path: path, isGit: false)
        p.stacks = stacks(at: path)
        p.artifacts = ArtifactRules.find(in: path, isGit: false)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        p.lastActivity = names.filter { !ArtifactRules.allNames.contains($0) && $0 != ".DS_Store" }
            .compactMap { Paths.mtime(path + "/" + $0) }.max()
        return p
    }

    func analyzeGit(_ path: String) -> Project {
        var p = Project(path: path, isGit: true)
        p.stacks = stacks(at: path)
        let remote = Git.run(["config", "--get", "remote.origin.url"], in: path, timeout: 5).trimmed
        p.remoteURL = remote.isEmpty ? nil : remote

        let raw = Git.parseWorktrees(Git.run(["worktree", "list", "--porcelain"], in: path).stdout)
        let main = raw.first { $0.path == path } ?? raw.first
        let linked = raw.filter { $0.path != main?.path && !$0.isBare }
        p.currentBranch = main?.branch
        p.defaultBranch = Git.defaultBranch(in: path, fallback: main?.branch)

        // Branches
        let format = ["refname:short", "objectname", "committerdate:unix", "upstream:short", "upstream:track", "worktreepath"]
            .map { "%(\($0))" }.joined(separator: "%09")
        var branches: [BranchInfo] = []
        for line in Git.run(["for-each-ref", "refs/heads", "--format=\(format)"], in: path).lines {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 6 else { continue }
            var b = BranchInfo(name: f[0], head: f[1])
            b.lastCommit = TimeInterval(f[2]).map { Date(timeIntervalSince1970: $0) }
            b.upstream = f[3].isEmpty ? nil : f[3]
            b.upstreamGone = f[4].contains("gone")
            if let range = f[4].range(of: #"ahead (\d+)"#, options: .regularExpression) {
                b.ahead = Int(f[4][range].dropFirst("ahead ".count)) ?? 0
            }
            b.worktreePath = f[5].isEmpty ? nil : f[5]
            branches.append(b)
        }
        let commitDates = Dictionary(branches.map { ($0.name, $0.lastCommit) }, uniquingKeysWith: { a, _ in a })

        var merged = Set<String>()
        var base = p.defaultBranch ?? "HEAD"
        if let def = p.defaultBranch {
            let hasRemote = Git.run(["show-ref", "--verify", "--quiet", "refs/remotes/origin/\(def)"], in: path, timeout: 5).ok
            base = hasRemote ? "origin/\(def)" : def
            merged = Set(Git.run(["branch", "--merged", base, "--format=%(refname:short)"], in: path).lines)
        }

        let others = branches.filter { $0.name != p.defaultBranch }
        var prs: [String: PullRequest] = [:]
        if config.useGitHub, !others.isEmpty, remote.contains("github.com"), Shell.which("gh") != nil {
            prs = Git.pullRequests(in: path) ?? [:]
        }

        func verdict(branch: String?, head: String, dirty: Int, locked: Bool, prunable: Bool, last: Date?,
                     worktree: String? = nil, checkedOut: String? = nil) -> VerdictOutput {
            var i = VerdictInput()
            i.dirtyFiles = dirty; i.isLocked = locked; i.isPrunable = prunable
            i.processInside = worktree.map(hasProcess(inside:)) ?? false
            i.checkedOut = checkedOut
            i.branch = branch; i.defaultBranch = p.defaultBranch
            i.lastActivity = last; i.staleDays = config.staleDays
            if let branch, branch != p.defaultBranch {
                let info = branches.first { $0.name == branch }
                i.pr = prs[branch]
                i.upstreamGone = info?.upstreamGone ?? false
                i.mergedIntoDefault = merged.contains(branch)
                if let pr = i.pr, pr.state == "MERGED" {
                    i.tipInPR = pr.headOid == head || Git.isAncestor(head, of: pr.headOid, in: path)
                } else if i.mergedIntoDefault {
                    i.hasNoOwnCommits = Git.hasNoOwnCommits(tip: head, base: base, in: path)
                }
            }
            return decideVerdict(i)
        }

        // Main checkout
        let mainCommit = main?.branch.flatMap { commitDates[$0] ?? nil }
        p.dirtyFiles = Git.dirtyCount(in: path)
        var latest = Scanner.activity(gitDir: path + "/.git", commit: mainCommit)
        let linkedPaths = Set(linked.map(\.path))
        p.artifacts = ArtifactRules.find(in: path, isGit: true, excluding: linkedPaths)

        // Linked worktrees
        for w in linked {
            var wt = Worktree(path: w.path, branch: w.branch, head: w.head)
            wt.isLocked = w.isLocked
            let exists = Paths.isRealDirectory(w.path)
            if exists {
                wt.dirtyFiles = Git.dirtyCount(in: w.path)
                var commit = w.branch.flatMap { commitDates[$0] ?? nil }
                if commit == nil {
                    let ts = Git.run(["log", "-1", "--format=%ct"], in: w.path, timeout: 5).trimmed
                    commit = TimeInterval(ts).map { Date(timeIntervalSince1970: $0) }
                }
                wt.lastActivity = Scanner.activity(gitDir: Git.gitDir(for: w.path), commit: commit)
                wt.artifacts = ArtifactRules.find(in: w.path, isGit: true, excluding: linkedPaths.subtracting([w.path]))
            }
            let v = verdict(branch: w.branch, head: w.head, dirty: wt.dirtyFiles, locked: w.isLocked,
                            prunable: w.isPrunable || !exists, last: wt.lastActivity, worktree: exists ? w.path : nil)
            wt.verdict = v.verdict; wt.reason = v.reason; wt.branchFullyMerged = v.branchFullyMerged
            wt.processInside = exists && hasProcess(inside: w.path)
            wt.pr = w.branch.flatMap { prs[$0] }
            if let a = wt.lastActivity { latest = max(latest ?? a, a) }
            p.worktrees.append(wt)
        }
        p.lastActivity = latest

        // Other local branches
        p.branches = others.map { b in
            var b = b
            b.pr = prs[b.name]
            b.mergedIntoDefault = merged.contains(b.name)
            if let wt = p.worktrees.first(where: { $0.branch == b.name }) {
                b.verdict = wt.verdict; b.reason = wt.reason; b.branchFullyMerged = wt.branchFullyMerged
            } else {
                let dirty = b.name == p.currentBranch ? p.dirtyFiles : 0
                // Checked out in the main checkout (or any worktree git knows about): in use.
                let place = b.worktreePath ?? (b.name == p.currentBranch ? path : nil)
                let v = verdict(branch: b.name, head: b.head, dirty: dirty, locked: false, prunable: false,
                                last: b.lastCommit, checkedOut: place)
                b.verdict = v.verdict; b.reason = v.reason; b.branchFullyMerged = v.branchFullyMerged
            }
            return b
        }
        p.backup = Backup.assess(repo: path, project: p)
        p.processInside = processCwds.contains { cwd in
            (cwd == path || cwd.hasPrefix(path + "/")) && !linkedPaths.contains { cwd == $0 || cwd.hasPrefix($0 + "/") }
        }
        return p
    }

    // MARK: Scan

    public func scan() -> ScanResult {
        let start = Date()
        progress("Looking for projects…")
        processCwds = SystemStats.allWorkingDirectories()
        let found = discover()
        progress("Inspecting \(found.count) projects…")
        var done = 0
        let lock = NSLock()
        var projects = parallelMap(found, concurrency: 4) { [self] item -> Project in
            let p = item.isGit ? analyzeGit(item.path) : analyzePlain(item.path)
            lock.lock(); done += 1; let n = done; lock.unlock()
            progress("Inspected \(n)/\(found.count): \(p.name)")
            return p
        }

        var paths: [String] = []
        for p in projects {
            paths.append(p.path)
            paths += p.artifacts.map(\.path)
            for w in p.worktrees where w.verdict != .prunable {
                paths.append(w.path)
                paths += w.artifacts.map(\.path)
            }
        }
        progress("Measuring \(paths.count) folders…")
        let measured = parallelMap(paths, concurrency: 6) { Paths.diskUsage($0) }
        let sizes = Dictionary(zip(paths, measured), uniquingKeysWith: { a, _ in a })
        for i in projects.indices {
            projects[i].sizeBytes = sizes[projects[i].path] ?? 0
            for j in projects[i].artifacts.indices {
                projects[i].artifacts[j].sizeBytes = sizes[projects[i].artifacts[j].path] ?? 0
                projects[i].artifacts[j].modified = Paths.mtime(projects[i].artifacts[j].path)
            }
            projects[i].artifacts.sort { $0.sizeBytes > $1.sizeBytes }
            for j in projects[i].worktrees.indices {
                projects[i].worktrees[j].sizeBytes = sizes[projects[i].worktrees[j].path] ?? 0
                for k in projects[i].worktrees[j].artifacts.indices {
                    let path = projects[i].worktrees[j].artifacts[k].path
                    projects[i].worktrees[j].artifacts[k].sizeBytes = sizes[path] ?? 0
                    projects[i].worktrees[j].artifacts[k].modified = Paths.mtime(path)
                }
            }
        }
        projects.sort { $0.sizeBytes > $1.sizeBytes }
        let result = ScanResult(
            date: Date(), roots: config.roots, projects: projects,
            duration: Date().timeIntervalSince(start), gitHubChecked: config.useGitHub)
        if persist { ScanStore.save(result) }
        progress("Done")
        return result
    }
}
