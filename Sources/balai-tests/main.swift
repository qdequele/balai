import Foundation
@testable import BalaiCore

var failures = 0
var checks = 0
func expect(_ condition: @autoclosure () throws -> Bool, line: UInt = #line) {
    checks += 1
    if (try? condition()) != true { failures += 1; print("    FAILED expectation at line \(line)") }
}
func expectThrows(line: UInt = #line, _ body: () throws -> Void) {
    checks += 1
    do { try body(); failures += 1; print("    FAILED: expected an error at line \(line)") } catch {}
}
func test(_ name: String, _ body: () throws -> Void) {
    let before = failures
    do { try body() } catch { failures += 1; print("    threw: \(error)") }
    print("\(failures == before ? "ok  " : "FAIL") \(name)")
}

// Never write to the user's real action journal.
Journal.path = Paths.cacheDir + "/test-journal-\(UUID().uuidString).jsonl"
// Nor to the real count of what was tidied.
Tally.path = Paths.cacheDir + "/test-tally-\(UUID().uuidString).json"

let now = Date(timeIntervalSince1970: 1_800_000_000)
func daysAgo(_ n: Double) -> Date { now.addingTimeInterval(-n * 86400) }
func input(_ configure: (inout VerdictInput) -> Void) -> VerdictInput {
    var i = VerdictInput()
    i.branch = "feature"; i.defaultBranch = "main"; i.lastActivity = daysAgo(3)
    configure(&i)
    return i
}
func pr(_ state: String) -> PullRequest {
    PullRequest(number: 7, title: "t", state: state, url: "", headOid: "abc")
}

do {  // VerdictTests
    test("uncommittedWorkAlwaysWins") {
        let v = decideVerdict(input { $0.dirtyFiles = 2; $0.pr = pr("MERGED"); $0.tipInPR = true }, now: now)
        expect(v.verdict == .dirty)
    }

    test("mergedPullRequestWithRemoteGoneIsDone") {
        let v = decideVerdict(input { $0.pr = pr("MERGED"); $0.tipInPR = true; $0.upstreamGone = true }, now: now)
        expect(v.verdict == .done && v.branchFullyMerged)
    }

    test("mergedPullRequestWithRemoteStillThereNeedsReview") {
        let v = decideVerdict(input { $0.pr = pr("MERGED"); $0.tipInPR = true }, now: now)
        expect(v.verdict == .review && !v.branchFullyMerged)
    }

    test("mergedPullRequestWithNewerLocalCommitsNeedsReview") {
        let v = decideVerdict(input { $0.pr = pr("MERGED"); $0.tipInPR = false }, now: now)
        expect(v.verdict == .review && !v.branchFullyMerged)
    }

    test("freshBranchIsNotDone") {
        let v = decideVerdict(input { $0.mergedIntoDefault = true; $0.hasNoOwnCommits = true; $0.lastActivity = daysAgo(1) }, now: now)
        expect(v == .init(verdict: .active, reason: "no commits yet"))
    }

    test("unusedBranchIsOnlyEverReview") {
        let v = decideVerdict(input {
            $0.mergedIntoDefault = true; $0.hasNoOwnCommits = true; $0.lastActivity = daysAgo(90); $0.upstreamGone = true
        }, now: now)
        expect(v.verdict == .review)
    }

    test("mergedByAncestryWithRemoteGoneIsDoneButNeverForced") {
        let v = decideVerdict(input { $0.mergedIntoDefault = true; $0.upstreamGone = true }, now: now)
        expect(v.verdict == .done && !v.branchFullyMerged)
    }

    // (i) The rule that deleted active branches: ancestry merge alone is not abandonment.
    test("mergedByAncestryWithRemoteStillThereIsReviewAndKeepsTheBranch") {
        let v = decideVerdict(input { $0.mergedIntoDefault = true; $0.lastActivity = daysAgo(5) }, now: now)
        expect(v.verdict == .review && !v.branchFullyMerged)
        var w = Worktree(path: "/r/.claude/worktrees/feature", branch: "feature", head: "h")
        w.verdict = v.verdict; w.reason = v.reason; w.branchFullyMerged = v.branchFullyMerged; w.lastActivity = daysAgo(5)
        var b = BranchInfo(name: "feature", head: "h")
        b.worktreePath = w.path; b.verdict = v.verdict
        var loose = BranchInfo(name: "synced", head: "s")
        loose.verdict = v.verdict
        var p = Project(path: "/r", isGit: true)
        p.worktrees = [w]; p.branches = [b, loose]
        let scan = ScanResult(date: now, roots: [], projects: [p], duration: 0, gitHubChecked: false)
        let c = Candidates.compute(scan, config: BalaiConfig(), now: now)
        expect(c.count == 1 && c[0].kind == .worktree && c[0].confidence == .review)
        expect(c.allSatisfy { !$0.deleteBranch && !$0.forceDeleteBranch })
    }

    // (ii) Recent work wins over any merge state.
    test("mergedPullRequestActiveAnHourAgoIsActive") {
        let v = decideVerdict(input {
            $0.pr = pr("MERGED"); $0.tipInPR = true; $0.upstreamGone = true; $0.mergedIntoDefault = true
            $0.lastActivity = now.addingTimeInterval(-3600)
        }, now: now)
        expect(v.verdict == .active)
    }

    test("runningProcessOrCheckoutMeansActive") {
        let proven: (inout VerdictInput) -> Void = { $0.pr = pr("MERGED"); $0.tipInPR = true; $0.upstreamGone = true; $0.lastActivity = daysAgo(60) }
        expect(decideVerdict(input { proven(&$0); $0.processInside = true }, now: now).verdict == .active)
        expect(decideVerdict(input { proven(&$0); $0.checkedOut = "/r" }, now: now).verdict == .active)
    }

    test("deletedRemoteBranchIsNotProofOfMerge") {
        let v = decideVerdict(input { $0.upstreamGone = true }, now: now)
        expect(v.verdict == .review && !v.branchFullyMerged)
    }

    test("oldUnmergedBranchIsStale") {
        expect(decideVerdict(input { $0.lastActivity = daysAgo(45) }, now: now).verdict == .stale)
    }

    test("lockedAndMissingWorktrees") {
        expect(decideVerdict(input { $0.isLocked = true }, now: now).verdict == .locked)
        expect(decideVerdict(input { $0.isPrunable = true; $0.isLocked = true }, now: now).verdict == .prunable)
    }
}

do {  // ParsingTests
    test("worktreePorcelain") {
        let text = """
            worktree /repo
            HEAD 1111
            branch refs/heads/main

            worktree /repo/.claude/worktrees/a
            HEAD 2222
            branch refs/heads/claude/a
            locked agent running

            worktree /gone
            HEAD 3333
            detached
            prunable gitdir file points to non-existent location

            """
        let w = Git.parseWorktrees(text)
        expect(w.count == 3)
        expect(w[0].branch == "main" && !w[0].isLocked)
        expect(w[1].branch == "claude/a" && w[1].isLocked)
        expect(w[2].branch == nil && w[2].isPrunable)
    }

    test("dockerSizes") {
        expect(Caches.parseDockerSize("1.5GB (34%)") == 1_500_000_000)
        expect(Caches.parseDockerSize("0B") == 0)
        expect(Caches.parseDockerSize("12.3kB") == 12_300)
    }

    test("olderDockerBuilds") {
        func img(_ id: String, _ refs: [String], days: Double, service: String?, layers: [String], containers: Int = 0) -> Caches.DockerImage {
            Caches.DockerImage(id: id, refs: refs, created: daysAgo(days), service: service, layers: layers,
                               containers: containers, uniqueSize: 10)
        }
        let web = ["base1", "base2", "deps", "code"]
        let images = [
            img("new", ["wt-b-web:latest"], days: 1, service: "web", layers: web + ["v3"]),
            img("old", ["wt-a-web:latest"], days: 5, service: "web", layers: web + ["v1"]),
            img("older-in-use", ["wt-c-web:latest"], days: 9, service: "web", layers: web + ["v0"], containers: 1),
            // Same service name, different Dockerfile: its own group, and the newest of it.
            img("other", ["api-web:latest"], days: 20, service: "web", layers: ["x1", "x2", "x3", "x4", "x5"]),
            img("dangling", [], days: 30, service: "web", layers: web),
            img("dangling-used", [], days: 30, service: nil, layers: ["z"], containers: 2),
            // Pulled images are never touched, even older versions.
            img("pg16", ["postgres:16"], days: 40, service: nil, layers: ["p"]),
            img("pg17", ["postgres:17"], days: 10, service: nil, layers: ["p", "q"]),
        ]
        expect(Set(Caches.supersededBuilds(images).map(\.id)) == ["old", "dangling"])
        expect(Caches.references(Caches.supersededBuilds(images)).sorted() == ["dangling", "wt-a-web:latest"])
        expect(Caches.parseDockerDate("2026-11-22T18:58:20.59700983+01:00") != nil)
        expect(Caches.parseDockerDate("2026-11-11T23:34:42.806592463Z") != nil)
    }

    test("imageRemovalSelectionAndMCPConfirmation") {
        func img(_ id: String, _ refs: [String], containers: Int) -> Caches.DockerImage {
            Caches.DockerImage(id: id, refs: refs, created: daysAgo(3), service: nil, layers: ["l"],
                               containers: containers, uniqueSize: 10, size: 100)
        }
        let images = [img("used", ["postgres:17"], containers: 1), img("free", ["ruby:4.0"], containers: 0),
                      img("dangling", [], containers: 0)]
        // `prune -a` semantics: every image no container uses, current ones included.
        expect(Caches.selectImages("docker-images", from: images)?.map(\.id).sorted() == ["dangling", "free"])
        expect(Caches.selectImages("docker-build", from: images) == nil)
        // MCP never removes images without confirm_images=true, whatever Docker's state.
        let server = MCPServer()
        for id in ["cache:docker-images", "cache:docker-old-builds"] {
            let response = server.handle(["jsonrpc": "2.0", "id": 9, "method": "tools/call",
                                          "params": ["name": "clean", "arguments": ["ids": [id], "dry_run": false]]])
            let text = (((response?["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            expect(!text.contains("\"freed\" : \"") || text.contains("\"freed\" : \"Zero KB\"") || text.contains("\"freed\" : \"0 bytes\""))
            expect(text.contains("refused") || text.contains("unknown or empty cache") || text.contains("could not be queried"))
        }
    }

    test("tomlEditing") {
        let config = "[build]\njobs = 4\n\n[net]\ngit-fetch-with-cli = true\n"
        expect(TomlLite.value(section: "build", key: "jobs", in: config) == "4")
        expect(TomlLite.value(section: "net", key: "jobs", in: config) == nil)
        let added = TomlLite.setting(section: "build", key: "target-dir", rawValue: "\"/x\"", in: config)
        expect(TomlLite.value(section: "build", key: "target-dir", in: added) == "/x")
        expect(TomlLite.value(section: "build", key: "jobs", in: added) == "4")
        let fresh = TomlLite.setting(section: "profile.dev", key: "debug", rawValue: "\"line-tables-only\"", in: "")
        expect(fresh == "[profile.dev]\ndebug = \"line-tables-only\"\n")
        let replaced = TomlLite.setting(section: "build", key: "jobs", rawValue: "8", in: config)
        expect(TomlLite.value(section: "build", key: "jobs", in: replaced) == "8")
    }

    test("cargoSharedTargetDir") {
        let dir = Paths.cacheDir + "/test-target-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let config = "[build]\ntarget-dir = \"\(dir)\"\n"
        expect(Caches.resolveCargoTargetDir(env: "", config: config) == dir)
        expect(Caches.resolveCargoTargetDir(env: dir, config: "") == dir)
        expect(Caches.resolveCargoTargetDir(env: "", config: "") == nil)
        expect(Caches.resolveCargoTargetDir(env: "/", config: "") == nil)
        expect(Caches.resolveCargoTargetDir(env: Paths.home, config: "") == nil)
        expect(Caches.resolveCargoTargetDir(env: "relative/target", config: "") == nil)
    }
}

do {  // SafetyTests
    test("refusesAnythingThatIsNotAnArtifact") {
        expectThrows { try Cleaner.validateArtifact("/usr/lib/node_modules") }
        expectThrows { try Cleaner.validateArtifact(Paths.home + "/node_modules") }
        expectThrows { try Cleaner.validateArtifact(Paths.home + "/Projects/app/src") }
        expectThrows { try Cleaner.validateArtifact(Paths.home + "/Projects/app/../../x/node_modules") }
    }

    test("artifactDetectionAndCleaningInARealRepo") {
        let fm = FileManager.default
        let root = Paths.home + "/Library/Caches/balai/test-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: root) }
        let repo = root + "/repo"
        for dir in ["node_modules/a", "dist", "build", "src", "crate/target/debug"] {
            try fm.createDirectory(atPath: repo + "/" + dir, withIntermediateDirectories: true)
        }
        fm.createFile(atPath: repo + "/crate/Cargo.toml", contents: Data())
        fm.createFile(atPath: repo + "/build/tracked.txt", contents: Data("x".utf8))
        try "dist\nnode_modules\ntarget\n".write(toFile: repo + "/.gitignore", atomically: true, encoding: .utf8)
        expect(Git.run(["init", "-q", "-b", "main"], in: repo).ok)
        _ = Git.run(["add", "."], in: repo)
        expect(Git.run(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "init"], in: repo).ok)

        let names = Set(ArtifactRules.find(in: repo, isGit: true).map { String($0.path.dropFirst(repo.count + 1)) })
        // `build` is tracked, so it is source, not an artifact.
        expect(names == ["node_modules", "dist", "crate/target"])

        // A finished worktree is removed with its branch; a dirty one is refused.
        _ = Git.run(["worktree", "add", "-q", "-b", "done", root + "/wt-done"], in: repo)
        _ = Git.run(["worktree", "add", "-q", "-b", "wip", root + "/wt-wip"], in: repo)
        fm.createFile(atPath: root + "/wt-wip/new.txt", contents: Data())
        expect(!Cleaner.removeWorktree(repo: repo, path: root + "/wt-wip", prune: false).ok)
        expect(fm.fileExists(atPath: root + "/wt-wip/new.txt"))
        expect(Cleaner.removeWorktree(repo: repo, path: root + "/wt-done", prune: false).ok)
        expect(Cleaner.deleteBranch(repo: repo, name: "done", force: false).ok)

        try Cleaner.deleteArtifact(repo + "/node_modules")
        expect(!fm.fileExists(atPath: repo + "/node_modules"))
    }
}

do {  // MCPTests
    test("handshakeAndToolList") {
        let server = MCPServer()
        let initialize = server.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]])
        expect((initialize?["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-06-18")
        expect(server.handle(["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
        let list = server.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        let tools = (list?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        expect(tools.count == 6)
        expect(JSONSerialization.isValidJSONObject(list as Any))
        let status = server.handle(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "dev_env_status"]])
        expect((status?["result"] as? [String: Any])?["isError"] as? Bool == false)
    }
}

do {  // JournalTests
    // (iii) Every branch deletion is journaled with its tip and can be undone.
    test("journalAndUndoRestoreADeletedBranch") {
        let fm = FileManager.default
        let root = Paths.cacheDir + "/test-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: root) }
        let repo = root + "/repo"
        try fm.createDirectory(atPath: repo, withIntermediateDirectories: true)
        let commit = ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m"]
        expect(Git.run(["init", "-q", "-b", "main"], in: repo).ok)
        expect(Git.run(commit + ["init"], in: repo).ok)
        expect(Git.run(["checkout", "-q", "-b", "feature"], in: repo).ok)
        expect(Git.run(commit + ["work"], in: repo).ok)
        let tip = Git.run(["rev-parse", "HEAD"], in: repo).trimmed
        expect(Git.run(["checkout", "-q", "main"], in: repo).ok)
        // Unmerged: -d refuses and nothing is restorable; -D (merged-PR proof only) deletes.
        expect(!Cleaner.deleteBranch(repo: repo, name: "feature", force: false).ok)
        expect(Journal.restorableBranches().allSatisfy { $0.repo != repo })
        expect(Cleaner.deleteBranch(repo: repo, name: "feature", force: true).ok)
        expect(!Git.run(["show-ref", "--verify", "--quiet", "refs/heads/feature"], in: repo).ok)

        let entry = Journal.restorableBranches().first { $0.repo == repo }
        expect(entry?.branch == "feature" && entry?.tip == tip)
        let lines = try String(contentsOfFile: Journal.path, encoding: .utf8).split(separator: "\n")
        expect(lines.contains { $0.contains("\"started\"") } && lines.contains { $0.contains("\"ok\"") })

        guard let entry else { return }
        expect(Journal.restore(entry).ok)
        expect(Git.run(["rev-parse", "refs/heads/feature"], in: repo).trimmed == tip)
        expect(!Journal.restorableBranches().contains { $0.id == entry.id })
        // Refuses to overwrite an existing branch.
        expect(!Journal.restore(entry).ok)
    }
}

do {  // AutoTidyTests
    test("autoTidyPlanTakesOnlyTheObvious") {
        func wt(_ name: String, _ verdict: Verdict, days: Double, deps: Int64 = 0) -> Worktree {
            var w = Worktree(path: "/r/wt/\(name)", branch: name, head: "h")
            w.verdict = verdict; w.lastActivity = daysAgo(days); w.sizeBytes = 50
            if deps > 0 { w.artifacts = [Artifact(path: w.path + "/node_modules", kind: .deps, tool: "npm", sizeBytes: deps)] }
            return w
        }
        var stale = Project(path: "/r", isGit: true)
        stale.lastActivity = daysAgo(60)
        stale.artifacts = [Artifact(path: "/r/node_modules", kind: .deps, tool: "npm", sizeBytes: 100)]
        stale.worktrees = [
            wt("done-old", .done, days: 10), wt("done-recent", .done, days: 3),
            wt("review", .review, days: 40), wt("active-merged", .active, days: 1, deps: 70),
            wt("gone", .prunable, days: 90),
        ]
        var loose = BranchInfo(name: "loose", head: "l")
        loose.verdict = .done; loose.upstreamGone = true; loose.lastCommit = daysAgo(20)
        var remoteThere = BranchInfo(name: "remote-there", head: "r")
        remoteThere.verdict = .review; remoteThere.lastCommit = daysAgo(20)
        stale.branches = [loose, remoteThere]
        var recent = Project(path: "/s", isGit: true)
        recent.lastActivity = daysAgo(2)
        recent.artifacts = [Artifact(path: "/s/node_modules", kind: .deps, tool: "npm", sizeBytes: 100)]
        let scan = ScanResult(date: now, roots: [], projects: [stale, recent], duration: 0, gitHubChecked: false)

        var config = BalaiConfig()
        let plan = AutoTidy.plan(scan: scan, config: config, now: now)
        expect(Set(plan.map(\.id)) == ["artifact:/r/node_modules", "worktree:/r/wt/done-old", "worktree:/r/wt/gone",
                                       "branch:/r#loose"])
        expect(plan.first { $0.id == "worktree:/r/wt/gone" }?.deleteBranch == false)
        config.autoTidyWorktrees = false
        expect(AutoTidy.plan(scan: scan, config: config, now: now).map(\.id) == ["artifact:/r/node_modules"])
        config.autoTidyArtifacts = false
        expect(AutoTidy.plan(scan: scan, config: config, now: now).isEmpty)
        expect(AutoTidy.reclaimed("Deleted Images:\nx\n\nTotal reclaimed space: 1.5GB") == 1_500_000_000)
    }

    test("launchAgentPlist") {
        let data = try AutoTidy.launchAgentPlist(cliPath: "/Apps/balai", hour: 9)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        expect(plist?["Label"] as? String == AutoTidy.agentLabel)
        expect(plist?["ProgramArguments"] as? [String] == ["/Apps/balai", "auto"])
        expect((plist?["StartCalendarInterval"] as? [String: Int])?["Hour"] == 9)
        expect(plist?["RunAtLoad"] as? Bool == false)
    }

    test("autoTidyEndToEndWithUndo") {
        let fm = FileManager.default
        let root = Paths.cacheDir + "/test-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: root) }
        let projects = root + "/projects", repo = projects + "/app", origin = root + "/remote/origin.git"
        let old = Int(Date().timeIntervalSince1970) - 40 * 86400
        @discardableResult func g(_ args: [String], _ dir: String) -> Bool {
            Shell.run("/usr/bin/env", ["GIT_AUTHOR_DATE=@\(old) +0000", "GIT_COMMITTER_DATE=@\(old) +0000",
                                       "git", "-c", "user.name=t", "-c", "user.email=t@t", "-C", dir] + args).ok
        }
        try fm.createDirectory(atPath: repo + "/node_modules/pkg", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: origin, withIntermediateDirectories: true)
        try "node_modules\n".write(toFile: repo + "/.gitignore", atomically: true, encoding: .utf8)
        try "{}".write(toFile: repo + "/package.json", atomically: true, encoding: .utf8)
        try String(repeating: "x", count: 64 * 1024).write(toFile: repo + "/node_modules/pkg/index.js", atomically: true, encoding: .utf8)
        expect(g(["init", "-q", "--bare", "-b", "main"], origin))
        expect(g(["init", "-q", "-b", "main"], repo))
        g(["add", "."], repo)
        expect(g(["commit", "-qm", "init"], repo))
        g(["remote", "add", "origin", origin], repo)
        expect(g(["push", "-q", "-u", "origin", "main"], repo))
        // done-feature: own commit, merged, remote branch deleted, in a linked worktree.
        expect(g(["worktree", "add", "-q", "-b", "done-feature", projects + "/app-done"], repo))
        expect(g(["commit", "-q", "--allow-empty", "-m", "done work"], projects + "/app-done"))
        expect(g(["push", "-q", "-u", "origin", "done-feature"], projects + "/app-done"))
        let doneTip = Git.run(["rev-parse", "done-feature"], in: repo).trimmed
        // kept-feature: merged too, but its remote branch still exists.
        expect(g(["branch", "kept-feature", "main"], repo))
        expect(g(["checkout", "-q", "kept-feature"], repo))
        expect(g(["commit", "-q", "--allow-empty", "-m", "kept work"], repo))
        expect(g(["push", "-q", "-u", "origin", "kept-feature"], repo))
        expect(g(["checkout", "-q", "main"], repo))
        expect(g(["merge", "-q", "--no-ff", "-m", "merge done", "done-feature"], repo))
        expect(g(["merge", "-q", "--no-ff", "-m", "merge kept", "kept-feature"], repo))
        expect(g(["push", "-q", "origin", "main"], repo))
        expect(g(["push", "-q", "origin", "--delete", "done-feature"], repo))
        expect(g(["fetch", "-q", "--prune"], repo))
        // Everything happened 40 days ago.
        let past = Date().addingTimeInterval(-40 * 86400)
        if let e = fm.enumerator(atPath: root) {
            for case let rel as String in e { try? fm.setAttributes([.modificationDate: past], ofItemAtPath: root + "/" + rel) }
        }

        var config = BalaiConfig()
        config.roots = [projects]; config.useGitHub = false; config.autoTidyDocker = false
        let scanner = Scanner(config: config)
        scanner.persist = false  // never replace the user's cached scan
        let scan = scanner.scan()
        let dry = AutoTidy.run(scan: scan, config: config, dryRun: true)
        expect(Set(dry.planned.map(\.id)) == ["artifact:\(repo)/node_modules", "worktree:\(projects)/app-done"])
        expect(fm.fileExists(atPath: projects + "/app-done"))  // dry run touched nothing

        let report = AutoTidy.run(scan: scan, config: config, dryRun: false)
        expect(report.failures.isEmpty)
        expect(!fm.fileExists(atPath: projects + "/app-done"))
        expect(!fm.fileExists(atPath: repo + "/node_modules"))
        expect(!Git.run(["show-ref", "--verify", "--quiet", "refs/heads/done-feature"], in: repo).ok)
        expect(Git.run(["show-ref", "--verify", "--quiet", "refs/heads/kept-feature"], in: repo).ok)
        expect(Journal.runs().first?.note?.hasPrefix("1 folders, 1 worktrees") == true)

        guard let entry = Journal.restorableBranches().first(where: { $0.repo == repo && $0.branch == "done-feature" }) else {
            expect(false); return
        }
        expect(entry.tip == doneTip)
        expect(Journal.restore(entry).ok)
        expect(Git.run(["rev-parse", "done-feature"], in: repo).trimmed == doneTip)
    }
}

do {  // WorktreeDependencyTests
    test("worktreeDependenciesAreOptInAndNotDuplicated") {
        func wt(_ name: String, _ verdict: Verdict, active: Double = 1, deps: Int64 = 100) -> Worktree {
            var w = Worktree(path: "/r/.claude/worktrees/\(name)", branch: name, head: "h")
            w.verdict = verdict; w.lastActivity = daysAgo(active); w.sizeBytes = deps + 10
            w.artifacts = [Artifact(path: w.path + "/node_modules", kind: .deps, tool: "npm", sizeBytes: deps)]
            return w
        }
        var p = Project(path: "/r", isGit: true)
        p.lastActivity = daysAgo(1)
        p.artifacts = [Artifact(path: "/r/node_modules", kind: .deps, tool: "npm", sizeBytes: 500)]
        p.worktrees = [
            wt("active", .active, deps: 300), wt("dirty", .dirty, deps: 200), wt("locked", .locked),
            wt("done", .done), wt("gone", .prunable),
            wt("old-open-pr", .active, active: 60),  // already a safe candidate (stale worktree folders)
            wt("empty", .active, deps: 0),
        ]
        let scan = ScanResult(date: now, roots: [], projects: [p], duration: 0, gitHubChecked: false)
        let all = Candidates.compute(scan, config: BalaiConfig(), now: now)
        let deps = all.filter { $0.confidence == .dependencies }
        // The main checkout of an active project is offered too (opt-in), alongside kept worktrees.
        expect(deps.map(\.path) == ["/r/node_modules", "/r/.claude/worktrees/active/node_modules",
                                    "/r/.claude/worktrees/dirty/node_modules", "/r/.claude/worktrees/locked/node_modules"])
        expect(deps.allSatisfy { $0.kind == .artifact && !$0.deleteBranch })
        expect(Set(all.map(\.id)).count == all.count)  // no duplicate ids
        expect(all.first { $0.path.hasSuffix("old-open-pr/node_modules") }?.confidence == .safe)
        expect(all.first { $0.path == "/r/node_modules" }?.confidence == .dependencies)  // not stale: opt-in only
        // Asking for specific worktrees (project screen) includes any state but prunable.
        let picked = Candidates.worktreeDependencies(scan, only: ["/r/.claude/worktrees/done", "/r/.claude/worktrees/gone"])
        expect(picked.map(\.path) == ["/r/.claude/worktrees/done/node_modules"])
    }

    test("dependencyFiltersAndInUse") {
        func a(_ path: String, _ kind: ArtifactKind, _ size: Int64, days: Double) -> Artifact {
            var x = Artifact(path: path, kind: kind, tool: "t", sizeBytes: size)
            x.modified = daysAgo(days)
            return x
        }
        var busy = Project(path: "/busy", isGit: true)
        busy.lastActivity = daysAgo(1); busy.processInside = true
        busy.artifacts = [a("/busy/node_modules", .deps, 500, days: 2), a("/busy/.next", .build, 300, days: 40)]
        var quiet = Project(path: "/quiet", isGit: true)
        quiet.lastActivity = daysAgo(3)
        quiet.artifacts = [a("/quiet/.venv", .venv, 200, days: 100), a("/quiet/.turbo", .cache, 100, days: 10)]
        var w = Worktree(path: "/quiet/.claude/worktrees/x", branch: "x", head: "h")
        w.verdict = .active; w.lastActivity = daysAgo(1); w.processInside = true
        w.artifacts = [a(w.path + "/target", .build, 400, days: 1)]
        quiet.worktrees = [w]
        let scan = ScanResult(date: now, roots: [], projects: [busy, quiet], duration: 0, gitHubChecked: false)

        let deps = Candidates.dependencies(scan, now: now)
        expect(deps.map(\.sizeBytes) == [500, 400, 300, 200, 100])  // sorted by size, main and worktree alike
        expect(deps.first { $0.path == "/busy/node_modules" }?.owner == "main checkout")
        expect(deps.first { $0.path.hasSuffix("/target") }?.owner == "worktree x")
        expect(Set(deps.filter(\.inUse).map(\.path)) == ["/busy/node_modules", "/busy/.next", w.path + "/target"])
        expect(Candidates.filter(deps, kinds: [.build], now: now).map(\.path) == [w.path + "/target", "/busy/.next"])
        expect(Candidates.filter(deps, untouchedDays: 30, now: now).map(\.path) == ["/busy/.next", "/quiet/.venv"])
        // "Select all shown" leaves folders under a running process alone.
        expect(Candidates.selectable(deps).map(\.path) == ["/quiet/.venv", "/quiet/.turbo"])
        // "Clean everything": what is safe and the folders nothing is using; never "worth a look" or "in use".
        let safe = Candidate(id: "branch:/quiet#done", kind: .branch, confidence: .safe, title: "done", detail: "",
                             projectName: "quiet", repoPath: "/quiet", path: "/quiet", branch: "done", sizeBytes: 0)
        let look = Candidate(id: "worktree:/quiet/old", kind: .worktree, confidence: .review, title: "old", detail: "",
                             projectName: "quiet", repoPath: "/quiet", path: "/quiet/old", branch: "old", sizeBytes: 900)
        expect(Candidates.everything(deps + [safe, look]).map(\.id)
               == ["artifact:/quiet/.venv", "artifact:/quiet/.turbo", "branch:/quiet#done"])
        expect(deps.first { $0.path == "/busy/node_modules" }?.detail.contains("active yesterday") == true)
    }

    test("nestedBuildFoldersAreOneItem") {
        let fm = FileManager.default
        let root = Paths.cacheDir + "/test-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: root) }
        let repo = root + "/crate"
        for dir in ["src", "target/debug/build", "target-sanitize-address/aarch64-apple-darwin/debug/build",
                    "target-notes/build", "web/.next/cache", "web/.swc/plugins", "web/dist",
                    "wordpress/wp-includes/js/dist", "vendor/phpunit/coverage/build"] {
            try fm.createDirectory(atPath: repo + "/" + dir, withIntermediateDirectories: true)
        }
        fm.createFile(atPath: repo + "/Cargo.toml", contents: Data())
        fm.createFile(atPath: repo + "/target/CACHEDIR.TAG", contents: Data())
        fm.createFile(atPath: repo + "/target-sanitize-address/CACHEDIR.TAG", contents: Data())
        try "target*\n.next\n.swc\ndist\nbuild\n/wordpress/\n/vendor/\n".write(toFile: repo + "/.gitignore", atomically: true, encoding: .utf8)
        expect(Git.run(["init", "-q", "-b", "main"], in: repo).ok)
        let found = Set(ArtifactRules.find(in: repo, isGit: true).map { String($0.path.dropFirst(repo.count + 1)) })
        // One item per tree, at its top. target-notes has no CACHEDIR.TAG and is ignored as a whole, so its
        // `build` is not ignored at its own level and does not count; nor do `dist`/`build` in ignored vendored trees.
        expect(found == ["target", "target-sanitize-address", "web/.next", "web/.swc", "web/dist"])
        expect(ArtifactRules.isKnownArtifact(repo + "/target-sanitize-address"))
        expect(!ArtifactRules.isKnownArtifact(repo + "/target-notes"))
        expectThrows { try Cleaner.validateArtifact(repo + "/target-notes") }
        try Cleaner.validateArtifact(repo + "/target-sanitize-address")
    }

    test("worktreeDependencyDeletionKeepsTheWorktree") {
        let fm = FileManager.default
        let root = Paths.cacheDir + "/test-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: root) }
        let repo = root + "/repo"
        try fm.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try "node_modules\n".write(toFile: repo + "/.gitignore", atomically: true, encoding: .utf8)
        expect(Git.run(["init", "-q", "-b", "main"], in: repo).ok)
        _ = Git.run(["add", "."], in: repo)
        expect(Git.run(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "init"], in: repo).ok)
        let wtPath = root + "/wt"
        expect(Git.run(["worktree", "add", "-q", "-b", "wip", wtPath], in: repo).ok)
        try fm.createDirectory(atPath: wtPath + "/node_modules/a", withIntermediateDirectories: true)
        fm.createFile(atPath: wtPath + "/wip.txt", contents: Data("uncommitted".utf8))

        var w = Worktree(path: wtPath, branch: "wip", head: "h")
        w.verdict = .dirty
        w.artifacts = [Artifact(path: wtPath + "/node_modules", kind: .deps, tool: "npm", sizeBytes: 1)]
        let c = Candidates.dependency(w.artifacts[0], in: w, of: Project(path: repo, isGit: true))
        expect(Cleaner.clean(c).ok)
        expect(!fm.fileExists(atPath: wtPath + "/node_modules"))
        expect(fm.fileExists(atPath: wtPath + "/wip.txt"))
        expect(Git.run(["worktree", "list"], in: repo).stdout.contains(wtPath))
        expect(Git.run(["show-ref", "--verify", "--quiet", "refs/heads/wip"], in: repo).ok)
    }
}

do {  // AgentSessionTests
    test("everyClaudeCodeSessionCountsOnce") {
        let cc = "/Users/u/Library/Application Support/Claude/claude-code/2.1.330/abc/claude.app/Contents/MacOS/claude"
        func p(_ pid: Int, _ ppid: Int, _ mb: Int64, _ args: String) -> ProcInfo {
            ProcInfo(pid: pid, ppid: ppid, rssBytes: mb << 20, cpu: 1, args: args)
        }
        let procs = [
            p(10, 1, 400, "/Applications/Claude.app/Contents/MacOS/Claude"),
            p(11, 10, 100, "/Applications/Claude.app/Contents/Frameworks/Claude Helper (Renderer).app/Contents/MacOS/Claude Helper (Renderer) --type=renderer"),
            p(12, 10, 1, "/Applications/Claude.app/Contents/Helpers/disclaimer --pgroup -- \(cc) --output-format stream-json"),
            p(13, 12, 500, "\(cc) --output-format stream-json --verbose"),
            p(14, 13, 50, "/bin/zsh -c make test"),
            // A sub-agent started by session 13: its own session, not part of 13's totals.
            p(15, 13, 300, "/Users/u/.local/bin/claude -p review"),
            p(16, 15, 20, "/bin/zsh -c ls"),
            p(17, 10, 1, "/Applications/Claude.app/Contents/Helpers/disclaimer --pgroup -- \(cc) --output-format stream-json"),
            p(18, 17, 200, "\(cc) --output-format stream-json --verbose"),
            // CLI background daemon: plumbing, but the session it hosts counts.
            p(20, 1, 160, "/Users/u/.local/bin/claude daemon run --origin transient"),
            p(21, 20, 80, "claude bg-spare --bg-spare /tmp/s.sock"),
            p(22, 20, 80, "/Users/u/.local/share/claude/ClaudeCode.app/Contents/MacOS/claude --bg-pty-host /tmp/p.sock 157 56"),
            p(23, 22, 350, "/Users/u/.local/share/claude/versions/2.1.330 --session-id 7f91 --agent claude"),
            // A JS shim and the agent it execs are one session.
            p(30, 1, 40, "node /opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js"),
            p(31, 30, 90, "/opt/homebrew/lib/node_modules/@openai/codex/vendor/codex"),
        ]
        let sessions = SystemStats.agentSessions(from: procs, cwds: { _ in [:] })
        let byPid = Dictionary(uniqueKeysWithValues: sessions.map { ($0.pid, $0) })
        expect(Set(byPid.keys) == [13, 15, 18, 23, 30])
        expect(byPid[13]?.processCount == 2 && byPid[13]?.rssBytes == 550 << 20)
        expect(byPid[15]?.processCount == 2 && byPid[15]?.rssBytes == 320 << 20)
        expect(byPid[13]?.launcher == "Claude" && byPid[18]?.launcher == "Claude")
        expect(byPid[15]?.launcher == "Claude")
        expect(byPid[23]?.launcher == "Claude Code background")
        expect(byPid[30]?.agent == "Codex" && byPid[30]?.processCount == 2)
    }
}

do {  // BackupTests
    test("backupClassificationOfRealRepos") {
        let fm = FileManager.default
        let root = Paths.cacheDir + "/test-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: root) }
        let origin = root + "/origin.git", base = root + "/base"
        @discardableResult func g(_ args: [String], _ dir: String) -> Bool {
            Git.run(["-c", "user.name=t", "-c", "user.email=t@t"] + args, in: dir).ok
        }
        try fm.createDirectory(atPath: origin, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: base, withIntermediateDirectories: true)
        expect(g(["init", "-q", "--bare", "-b", "main"], origin))
        expect(g(["init", "-q", "-b", "main"], base))
        try "node_modules\n.env\ndata/\n".write(toFile: base + "/.gitignore", atomically: true, encoding: .utf8)
        try "hello\n".write(toFile: base + "/README.md", atomically: true, encoding: .utf8)
        g(["add", "."], base)
        expect(g(["commit", "-qm", "init"], base))
        g(["remote", "add", "origin", origin], base)
        expect(g(["push", "-q", "-u", "origin", "main"], base))

        func clone(_ name: String) -> String {
            let path = root + "/" + name
            _ = Git.run(["clone", "-q", origin, path], in: root)
            return path
        }
        var config = BalaiConfig()
        config.useGitHub = false
        func safety(_ path: String) -> BackupSafety? { Backup.assess(path: path, config: config)?.backup }

        // Clean and pushed; an ignored dependency folder does not count.
        let clean = clone("clean")
        try fm.createDirectory(atPath: clean + "/node_modules/pkg", withIntermediateDirectories: true)
        fm.createFile(atPath: clean + "/node_modules/pkg/index.js", contents: Data("x".utf8))
        expect(safety(clean)?.level == .recoverable)
        expect(safety(clean)?.reasons.isEmpty == true)

        let unpushed = clone("unpushed")
        expect(g(["commit", "-q", "--allow-empty", "-m", "local"], unpushed))
        expect(safety(unpushed).map { $0.level == .partly && $0.unpushedBranches == ["main"] } == true)

        let branch = clone("branch")
        expect(g(["checkout", "-q", "-b", "feature"], branch))
        expect(g(["commit", "-q", "--allow-empty", "-m", "feature work"], branch))
        expect(g(["checkout", "-q", "main"], branch))
        expect(safety(branch).map { $0.level == .partly && $0.unpushedBranches == ["feature"] } == true)

        let stash = clone("stash")
        try "changed\n".write(toFile: stash + "/README.md", atomically: true, encoding: .utf8)
        expect(g(["stash", "-q"], stash))
        expect(safety(stash).map { $0.level == .partly && $0.stashes == 1 && $0.uncommitted == 0 } == true)

        let dirty = clone("dirty")
        fm.createFile(atPath: dirty + "/new.txt", contents: Data("x".utf8))
        expect(safety(dirty).map { $0.level == .partly && $0.uncommitted == 1 } == true)

        let env = clone("env")
        fm.createFile(atPath: env + "/.env", contents: Data("SECRET=1".utf8))
        try fm.createDirectory(atPath: env + "/data", withIntermediateDirectories: true)
        fm.createFile(atPath: env + "/data/app.sqlite", contents: Data("db".utf8))
        let envSafety = safety(env)
        expect(envSafety?.level == .partly)
        expect(Set(envSafety?.preciousIgnored ?? []) == [".env", "data/app.sqlite"])

        let local = root + "/local"
        try fm.createDirectory(atPath: local, withIntermediateDirectories: true)
        expect(g(["init", "-q", "-b", "main"], local))
        expect(g(["commit", "-q", "--allow-empty", "-m", "only here"], local))
        expect(safety(local)?.level == .localOnly)
    }

    test("backupExclusionRoundTripIsJournaled") {
        let fm = FileManager.default
        let dir = Paths.cacheDir + "/test-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: dir) }
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func tmutil() -> String { Shell.run("/usr/bin/tmutil", ["isexcluded", dir], timeout: 30).stdout }
        // Under ~/Library/Caches tmutil reports everything as excluded; only trust it when it says Included.
        let tmutilMeaningful = tmutil().contains("[Included]")

        var p = Project(path: dir, isGit: true)
        p.backup = .classify(hasRemote: true, uncommitted: 0, unpushedBranches: [], stashes: 0,
                             preciousIgnored: [], preciousIgnoredCount: 0, otherIgnoredCount: 0)
        expect(!Backup.isExcluded(dir))
        _ = try Backup.exclude(p)
        expect(Backup.isExcluded(dir))
        if tmutilMeaningful { expect(tmutil().contains("[Excluded]")) }
        _ = try Backup.include(path: dir)
        expect(!Backup.isExcluded(dir))
        if tmutilMeaningful { expect(tmutil().contains("[Included]")) }

        // Local-only work is refused unless forced; no remote is refused always.
        p.backup = .classify(hasRemote: true, uncommitted: 2, unpushedBranches: [], stashes: 0,
                             preciousIgnored: [], preciousIgnoredCount: 0, otherIgnoredCount: 0)
        expectThrows { _ = try Backup.exclude(p) }
        expect(!Backup.isExcluded(dir))
        _ = try Backup.exclude(p, force: true)
        expect(Backup.isExcluded(dir))
        var scanP = p
        scanP.sizeBytes = 10
        let scan = ScanResult(date: now, roots: [], projects: [scanP], duration: 0, gitHubChecked: false)
        expect(Backup.staleExclusions(scan).map(\.path) == [dir])  // excluded but no longer recoverable
        _ = try Backup.include(path: dir)
        p.backup = .classify(hasRemote: false, uncommitted: 0, unpushedBranches: [], stashes: 0,
                             preciousIgnored: [], preciousIgnoredCount: 0, otherIgnoredCount: 0)
        expectThrows { _ = try Backup.exclude(p, force: true) }
        expect(!Backup.isExcluded(dir))

        let kinds = Journal.entries().filter { $0.repo == dir }.map(\.kind)
        expect(kinds.filter { $0 == .backupExclude }.count == 2 && kinds.filter { $0 == .backupInclude }.count == 2)
    }
}

do {  // DemoTests
    test("demoDataIsFictional") {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let scan = DemoData.scan(now: now)
        let blobs = [try encoder.encode(scan), try encoder.encode(DemoData.stats(now: now)), try encoder.encode(DemoData.caches()),
                     try encoder.encode(DemoData.tips()), try encoder.encode(DemoData.deletedBranches(now: now)),
                     try encoder.encode(DemoData.images(for: "docker-images", now: now))]
        let text = blobs.map { String(decoding: $0, as: UTF8.self) }.joined()
        expect(!text.contains(Paths.home) && !text.contains(NSUserName()))  // nothing from this Mac
        expect(scan.projects.allSatisfy { $0.path.hasPrefix(DemoData.home + "/") })
        // Paths outside the real home: every delete path refuses them anyway.
        expectThrows { try Cleaner.validateArtifact(DemoData.home + "/Code/orbit-api/target") }
        // Every worktree state is represented, and the tidy list is not empty.
        let verdicts = Set(scan.projects.flatMap(\.worktrees).map(\.verdict))
        expect(verdicts == [.done, .review, .stale, .dirty, .locked, .active, .prunable])
        expect(!Candidates.compute(scan, config: BalaiConfig.demo, now: now).isEmpty)
    }
}

do {  // UpdateSafetyTests
    test("translocatedAppNeverLinksTheCLI") {
        let saved = Optimizations.cliPath
        defer { Optimizations.cliPath = saved }
        Optimizations.cliPath = "/private/var/folders/x/AppTranslocation/ABC/d/Balai.app/Contents/MacOS/balai"
        // Refused before touching anything: a link to a translocated copy breaks, and Sparkle cannot update it.
        expectThrows { _ = try Optimizations.apply("cli-link", scan: nil) }
        expectThrows { _ = try Optimizations.apply("mcp-claude", scan: nil) }
    }
}

do {  // TimeMachineTests
    test("backupExclusionMatchesTmutil") {
        // Bytes `tmutil addexclusion` wrote on a throwaway folder (xattr -px).
        let tmutilHex = "62706C6973743030" + "5F1011636F6D2E6170706C652E6261636B757064"
            + "08000000000000010100000000000000010000000000000000000000000000001C"
        expect(Optimizations.tmExcludeValue.map { String(format: "%02X", $0) }.joined() == tmutilHex)

        let fm = FileManager.default
        let dir = Paths.cacheDir + "/tm-test-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: dir) }
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        expect(!Optimizations.isExcludedFromBackup(dir))
        expect(Optimizations.excludeFromBackup(dir) == nil)
        expect(Optimizations.isExcludedFromBackup(dir))
        expect(Optimizations.excludeFromBackup(dir + "/missing") != nil)
    }
}

do {  // TallyTests
    test("stepsGoFromOneGigabyteToOneExabyte") {
        expect(Milestones.steps.map(Milestones.label)
            == ["1 GB", "10 GB", "100 GB", "1 TB", "10 TB", "100 TB", "1 PB", "10 PB", "100 PB", "1 EB"])
        expect(Milestones.steps.first == 1_000_000_000 && Milestones.steps.last == 1_000_000_000_000_000_000)
        expect(Milestones.reached(999_999_999) == nil && Milestones.next(0) == 1_000_000_000)
        expect(Milestones.reached(1_000_000_000) == 1_000_000_000 && Milestones.next(1_000_000_000) == 10_000_000_000)
        expect(Milestones.next(.max) == nil && Milestones.progress(.max) == 1)
        expect(Milestones.progress(2_500_000_000) == 0.25)
        // Several steps in one cleanup: the highest is announced.
        expect(Milestones.crossed(from: 500_000_000, to: 12_000_000_000) == 10_000_000_000)
        expect(Milestones.crossed(from: 1_000_000_000, to: 9_000_000_000) == nil)
        expect(Milestones.celebration(from: 0, to: 1_500_000_000)?.contains("1 GB") == true)
        expect(Milestones.celebration(from: 2, to: 3) == nil)
    }

    test("tallyAddsUpAndSurvivesReloads") {
        let saved = (Tally.path, Journal.path)
        defer { try? FileManager.default.removeItem(atPath: Tally.path); (Tally.path, Journal.path) = saved }
        Tally.path = Paths.cacheDir + "/test-tally-\(UUID().uuidString).json"
        Journal.path = Paths.cacheDir + "/test-journal-\(UUID().uuidString).jsonl"
        defer { try? FileManager.default.removeItem(atPath: Journal.path) }
        expect(Tally.load().totalBytes == 0)
        expect(Tally.add(0) == (0, 0) && !FileManager.default.fileExists(atPath: Tally.path))
        expect(Tally.add(600_000_000) == (0, 600_000_000))
        expect(Tally.add(700_000_000) == (600_000_000, 1_300_000_000))
        expect(Tally.add(-5).after == 1_300_000_000)
        let tally = Tally.load()
        expect(tally.totalBytes == 1_300_000_000 && tally.cleanups == 2)
        // A longer file followed by a shorter one must still decode (written in place, then cut).
        expect(Tally.add(.max).after == .max && Tally.load().totalBytes == .max)
        // Concurrent cleanups lose nothing.
        try? FileManager.default.removeItem(atPath: Tally.path)
        DispatchQueue.concurrentPerform(iterations: 40) { _ in Tally.add(1_000) }
        expect(Tally.load() == Tally(totalBytes: 40_000, cleanups: 40, since: Tally.load().since))
    }

    test("tallyStartsFromWhatTheJournalKnows") {
        let saved = (Tally.path, Journal.path)
        defer { try? FileManager.default.removeItem(atPath: Tally.path); (Tally.path, Journal.path) = saved }
        Tally.path = Paths.cacheDir + "/test-tally-\(UUID().uuidString).json"
        Journal.path = Paths.cacheDir + "/test-journal-\(UUID().uuidString).jsonl"
        defer { try? FileManager.default.removeItem(atPath: Journal.path) }
        func line(_ kind: JournalEntry.Kind, _ bytes: Int64?, _ note: String?) {
            Journal.append(JournalEntry(id: UUID().uuidString, date: daysAgo(3), kind: kind, repo: "", branch: nil, tip: nil,
                                        worktreePath: nil, result: "ok", bytes: bytes, note: note))
        }
        line(.run, 4_000, "2 folders, docker prune")      // counted: the summary of an automatic run
        line(.folder, 3_000, nil)                          // part of that run
        line(.docker, 1_000, "docker image prune -f")      // part of that run
        line(.docker, 500, "docker-images: postgres:17")   // counted: a confirmed image removal
        line(.branch, nil, nil)
        let start = Tally.load()
        expect(start.totalBytes == 4_500 && start.cleanups == 2 && start.since == daysAgo(3))
        expect(Tally.add(100) == (4_500, 4_600))
        expect(Tally.load().since == daysAgo(3))
    }

    test("cleaningAFolderIsCounted") {
        let fm = FileManager.default
        let root = Paths.cacheDir + "/tally-test-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: root) }
        let folder = root + "/project/node_modules"
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let before = Tally.load()
        let c = Candidate(id: "artifact:\(folder)", kind: .artifact, confidence: .safe, title: "node_modules", detail: "",
                          projectName: "project", repoPath: root + "/project", path: folder, branch: nil, sizeBytes: 12_345)
        expect(Cleaner.clean(c).ok)
        expect(Tally.load().totalBytes == before.totalBytes + 12_345 && Tally.load().cleanups == before.cleanups + 1)
        expect(Cleaner.foreignOwnerHint(root) == nil)
        expect(Cleaner.foreignOwnerHint("/usr/bin/true")?.contains("belongs to root") == true)
        // A refused deletion frees nothing and counts nothing.
        expect(!Cleaner.clean(c).ok && Tally.load().totalBytes == before.totalBytes + 12_345)
    }
}

do {  // RecheckTests
    // The app can clean from a scan made hours ago: anything that moved since is kept.
    test("cleaningKeepsWhatChangedSinceTheScan") {
        let fm = FileManager.default
        let root = Paths.cacheDir + "/test-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: root) }
        let repo = root + "/repo"
        try fm.createDirectory(atPath: repo + "/node_modules/a", withIntermediateDirectories: true)
        let commit = ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m"]
        expect(Git.run(["init", "-q", "-b", "main"], in: repo).ok)
        try "node_modules\n.claude\n".write(toFile: repo + "/.gitignore", atomically: true, encoding: .utf8)
        _ = Git.run(["add", ".gitignore"], in: repo)
        expect(Git.run(commit + ["init"], in: repo).ok)
        let wt = repo + "/.claude/worktrees/feature"
        expect(Git.run(["worktree", "add", "-q", "-b", "feature", wt], in: repo).ok)
        expect(Git.run(commit + ["work"], in: wt).ok)
        expect(Git.run(["checkout", "-q", "main"], in: repo).ok)
        _ = Git.run(["-c", "user.name=t", "-c", "user.email=t@t", "merge", "-q", "--no-ff", "-m", "merge", "feature"], in: repo)

        // What a scan would have proposed.
        var w = Worktree(path: wt, branch: "feature", head: Git.run(["rev-parse", "HEAD"], in: wt).trimmed)
        w.verdict = .done; w.branchFullyMerged = true; w.lastActivity = Recheck.worktreeActivity(wt)
        var p = Project(path: repo, isGit: true)
        p.processInside = false
        let removal = Candidates.worktree(w, of: p, confidence: .safe)
        expect(removal.tip == w.head && removal.ownerPath == wt && removal.deleteBranch)
        let branch = Candidates.branch(BranchInfo(name: "feature", head: w.head), of: p)
        let folder = Candidates.dependency(Artifact(path: repo + "/node_modules", kind: .deps, tool: "npm", sizeBytes: 1), mainOf: p)
        expect(folder.ownerPath == repo && !folder.inUse)

        let idle = Recheck(workingDirectories: { [] })
        expect(idle.problem(with: removal) == nil && idle.problem(with: branch) == nil && idle.problem(with: folder) == nil)

        // A process started in the worktree: it stays, and so does the branch.
        let agent = Recheck(workingDirectories: { [wt + "/src"] })
        expect(agent.problem(with: removal) == "a running process works in it")
        let refused = Cleaner.clean(removal, recheck: agent)
        expect(!refused.ok && refused.freedBytes == 0 && refused.message.contains("since the scan"))
        expect(fm.fileExists(atPath: wt) && Git.run(["show-ref", "--verify", "--quiet", "refs/heads/feature"], in: repo).ok)
        // An agent in a worktree nested in the checkout does not make the checkout's own folders busy...
        expect(agent.problem(with: folder) == nil)
        // ...a process in the checkout itself does, unless it was already there when the folder was picked.
        let devServer = Recheck(workingDirectories: { [repo] })
        expect(devServer.problem(with: folder)?.contains("running process") == true)
        var known = folder; known.inUse = true
        expect(devServer.problem(with: known) == nil)
        expect(!Cleaner.clean(folder, recheck: devServer).ok && fm.fileExists(atPath: repo + "/node_modules"))

        // Worked on since the scan (index touched), same commit.
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(120)], ofItemAtPath: Git.gitDir(for: wt) + "/index")
        expect(idle.problem(with: removal) == "it was worked on")

        // New commits since the scan: `git branch -D` would have dropped them.
        expect(Git.run(commit + ["more work"], in: wt).ok)
        expect(idle.problem(with: removal) == "it has new commits")
        expect(idle.problem(with: branch) == "branch feature has new commits")
        expect(!Cleaner.clean(branch, recheck: idle).ok)
        expect(Git.run(["rev-parse", "feature"], in: repo).trimmed == Git.run(["rev-parse", "HEAD"], in: wt).trimmed)

        // A fresh look at the same worktree cleans it.
        w.head = Git.run(["rev-parse", "HEAD"], in: wt).trimmed; w.lastActivity = Recheck.worktreeActivity(wt)
        let fresh = Candidates.worktree(w, of: p, confidence: .safe)
        expect(Cleaner.clean(fresh, recheck: idle).ok)
        expect(!fm.fileExists(atPath: wt) && !Git.run(["show-ref", "--verify", "--quiet", "refs/heads/feature"], in: repo).ok)
        expect(Cleaner.clean(folder, recheck: idle).ok && !fm.fileExists(atPath: repo + "/node_modules"))
    }
}

do {  // LegacyTests
    test("oldFoldersMoveWithoutOverwriting") {
        let fm = FileManager.default
        let home = Paths.cacheDir + "/legacy-test-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: home) }
        let oldConfig = home + "/.config/range-ta-chambre", oldLogs = home + "/Library/Logs/range-ta-chambre"
        for dir in [oldConfig, oldLogs, home + "/Library/Logs/balai"] { try fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }
        try "old config".write(toFile: oldConfig + "/config.json", atomically: true, encoding: .utf8)
        try "old tally".write(toFile: oldConfig + "/tally.json", atomically: true, encoding: .utf8)
        try "old journal".write(toFile: oldLogs + "/actions.jsonl", atomically: true, encoding: .utf8)
        try "old log".write(toFile: oldLogs + "/auto.log", atomically: true, encoding: .utf8)
        try "new journal".write(toFile: home + "/Library/Logs/balai/actions.jsonl", atomically: true, encoding: .utf8)
        Legacy.moveFolders(home: home)
        let read = { (path: String) in try? String(contentsOfFile: home + path, encoding: .utf8) }
        // Everything moves over, and the emptied folder goes.
        expect(read("/.config/balai/config.json") == "old config" && read("/.config/balai/tally.json") == "old tally")
        expect(!fm.fileExists(atPath: oldConfig))
        // A file already there under the new name is kept, and the old one is not lost.
        expect(read("/Library/Logs/balai/actions.jsonl") == "new journal" && read("/Library/Logs/balai/auto.log") == "old log")
        expect(read("/Library/Logs/range-ta-chambre/actions.jsonl") == "old journal")
        // Twice is harmless; with nothing old it does nothing.
        Legacy.moveFolders(home: home)
        expect(read("/.config/balai/config.json") == "old config")
        expect(!fm.fileExists(atPath: home + "/Library/Caches/balai"))
    }
}

try? FileManager.default.removeItem(atPath: Journal.path)
try? FileManager.default.removeItem(atPath: Tally.path)
print("\n\(checks) checks, \(failures) failures")
exit(failures == 0 ? 0 : 1)
