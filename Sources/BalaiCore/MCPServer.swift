import Foundation

/// Model Context Protocol server over stdio (newline-delimited JSON-RPC 2.0).
public final class MCPServer {
    public static let version = "0.1.0"
    /// A stored scan older than this is refreshed before answering.
    static let scanMaxAge: TimeInterval = 3600
    /// Deleting relies on verdicts, so it wants a scan fresher than this.
    static let cleanMaxAge: TimeInterval = 600

    public init() {}

    // MARK: Tool definitions

    static func tool(_ name: String, _ description: String, _ properties: [String: Any] = [:],
                     required: [String] = [], readOnly: Bool = true) -> [String: Any] {
        [
            "name": name, "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required],
            "annotations": ["readOnlyHint": readOnly, "destructiveHint": !readOnly, "openWorldHint": false],
        ]
    }

    static let refresh: [String: Any] = [
        "type": "boolean", "description": "Rescan the disk instead of using the last scan (slow: 10-60 s).",
    ]

    static let tools: [[String: Any]] = [
        tool("dev_env_status",
             "Health of this development machine: free disk, memory pressure, CPU load, running coding agent sessions with their RAM/CPU, heaviest processes, and `warnings` when a limit set by the user is exceeded. Call it before heavy builds, installs or test runs; if `ok` is false, wait or lower parallelism."),
        tool("list_projects",
             "Development projects found on this Mac with disk usage, regenerable folders (node_modules, target, .venv...), git worktrees and their state (done, stale, dirty, active).",
             ["refresh": refresh,
              "name": ["type": "string", "description": "Only projects whose name or path contains this text."]]),
        tool("cleanup_candidates",
             "What can be tidied up: worktrees and branches whose work is merged, stale worktrees, and dependency/build folders of projects untouched for a long time. Each item has an `id` for the `clean` tool and a `confidence`: `safe` (finished work, regenerable folders of untouched projects), `review` (look first), or `dependencies` (node_modules/target/.next/... of a project or worktree that is still in use; the checkout, branch and uncommitted work are kept, but the folder must be reinstalled or rebuilt before working there again, so only clean those when the user asks; `in_use` means a process runs in that checkout).",
             ["refresh": refresh]),
        tool("list_caches",
             "Machine-wide caches with their size: package manager stores, build caches, Docker images and build cache, test browsers, agent session history."),
        tool("clean",
             "Remove items returned by `cleanup_candidates` (by id) or caches from `list_caches` (as `cache:<id>`). Dry run by default. Worktrees are removed without --force, so uncommitted work is never lost; only regenerable folders are deleted. Each item is checked again right before it is removed: one with new commits, recent work or a newly started process inside is kept (rescan with `cleanup_candidates` refresh=true to see it again). Ask the user before calling with dry_run=false.",
             ["ids": ["type": "array", "items": ["type": "string"], "description": "Candidate ids, or `cache:<id>`."],
              "dry_run": ["type": "boolean", "description": "Default true: only report what would happen."],
              "confirm_images": ["type": "boolean", "description": "Required (true), with dry_run=false, to remove Docker images (`cache:docker-images`, `cache:docker-old-builds`). Show the dry run's image list to the user first."]],
             required: ["ids"], readOnly: false),
        tool("optimization_tips",
             "Machine-level settings that reduce the disk, RAM and CPU cost of coding agents (shared Cargo target dir, sccache, pnpm, backup exclusions...) and whether each is applied."),
    ]

    // MARK: Tool implementations

    func currentScan(refresh: Bool, maxAge: TimeInterval = MCPServer.scanMaxAge) -> ScanResult {
        if !refresh, let scan = ScanStore.load(), Date().timeIntervalSince(scan.date) < maxAge { return scan }
        return Scanner().scan()
    }

    static func json(_ value: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Everything cleaned so far, by the app, the CLI and this server together.
    static func tidied() -> [String: Any] {
        let tally = Tally.load()
        var d: [String: Any] = ["total": formatBytes(tally.totalBytes), "total_bytes": tally.totalBytes, "cleanups": tally.cleanups]
        if let step = Milestones.reached(tally.totalBytes) { d["step_reached"] = Milestones.label(step) }
        if let next = Milestones.next(tally.totalBytes) { d["next_step"] = Milestones.label(next) }
        return d
    }

    static func describe(_ c: Candidate) -> [String: Any] {
        var d: [String: Any] = [
            "id": c.id, "kind": c.kind.rawValue, "confidence": c.confidence.rawValue, "project": c.projectName,
            "path": Paths.tilde(c.path), "reason": c.detail, "size": formatBytes(c.sizeBytes), "size_bytes": c.sizeBytes,
        ]
        if let branch = c.branch { d["branch"] = branch }
        if c.kind == .worktree { d["also_deletes_branch"] = c.deleteBranch }
        if c.confidence == .dependencies { d["in_use"] = c.inUse; d["artifact_kind"] = c.artifactKind?.rawValue ?? "" }
        return d
    }

    func call(_ name: String, _ args: [String: Any]) throws -> String {
        let config = BalaiConfig.load()
        switch name {
        case "dev_env_status":
            let s = SystemStats.snapshot(config: config)
            return MCPServer.json([
                "ok": s.ok, "warnings": s.warnings,
                "disk": ["free": formatBytes(s.diskFree), "total": formatBytes(s.diskTotal), "free_bytes": s.diskFree],
                "memory": ["used": formatBytes(s.memUsed), "total": formatBytes(s.memTotal),
                           "pressure": s.memoryPressure, "swap_used": formatBytes(s.swapUsed)],
                "cpu": ["load_1m": s.load1, "load_5m": s.load5, "cores": s.cores],
                "tidied": MCPServer.tidied(),
                "limits": ["min_free_disk_gb": config.minFreeDiskGB, "max_load_per_core": config.maxLoadPerCore,
                           "max_agent_sessions": config.maxAgentSessions],
                "agent_sessions": s.agents.map { a -> [String: Any] in
                    ["agent": a.agent, "pid": a.pid, "cwd": a.cwd.map(Paths.tilde) ?? "?", "processes": a.processCount,
                     "memory": formatBytes(a.rssBytes), "cpu_percent": a.cpu, "heaviest_child": a.heaviestChild ?? "", "launched_by": a.launcher ?? ""]
                },
                "top_processes": s.topProcesses.prefix(8).map { p -> [String: Any] in
                    ["name": p.name, "pid": p.pid, "memory": formatBytes(p.rssBytes), "cpu_percent": p.cpu]
                },
            ])
        case "list_projects":
            let scan = currentScan(refresh: args["refresh"] as? Bool ?? false)
            let filter = (args["name"] as? String)?.lowercased()
            let projects = scan.projects.filter { p in
                filter.map { p.path.lowercased().contains($0) } ?? true
            }
            return MCPServer.json([
                "scanned_at": ISO8601DateFormatter().string(from: scan.date),
                "projects": projects.map { p -> [String: Any] in
                    [
                        "name": p.name, "path": Paths.tilde(p.path), "stacks": p.stacks,
                        "size": formatBytes(p.sizeBytes), "regenerable": formatBytes(p.artifactBytes),
                        "branch": p.currentBranch ?? "", "uncommitted_files": p.dirtyFiles,
                        "last_activity": relativeAge(p.lastActivity),
                        "backup": p.backup.map { b -> [String: Any] in
                            ["recoverable_from_remote": b.level.rawValue, "local_only_work": b.reasons,
                             "excluded_from_time_machine": Backup.isExcluded(p.path)]
                        } ?? [:],
                        "artifacts": p.artifacts.prefix(10).map { ["path": Paths.tilde($0.path), "size": formatBytes($0.sizeBytes)] },
                        "worktrees": p.worktrees.map { w -> [String: Any] in
                            ["path": Paths.tilde(w.path), "branch": w.branch ?? "(detached)", "state": w.verdict.rawValue,
                             "reason": w.reason, "size": formatBytes(w.sizeBytes), "last_activity": relativeAge(w.lastActivity)]
                        },
                    ]
                },
            ])
        case "cleanup_candidates":
            let scan = currentScan(refresh: args["refresh"] as? Bool ?? false)
            let candidates = Candidates.compute(scan, config: config)
            let auto = Set(AutoTidy.plan(scan: scan, config: config).map(\.id))
            return MCPServer.json([
                "scanned_at": ISO8601DateFormatter().string(from: scan.date),
                "auto_tidy_enabled": config.autoTidy,
                "total_reclaimable": formatBytes(candidates.reduce(0) { $0 + $1.sizeBytes }),
                "candidates": candidates.map { c -> [String: Any] in
                    var d = MCPServer.describe(c)
                    d["auto_tidy"] = auto.contains(c.id)  // taken by the automatic mode
                    return d
                },
            ])
        case "list_caches":
            return MCPServer.json(Caches.scan().map { c -> [String: Any] in
                ["id": "cache:\(c.id)", "name": c.name, "category": c.category, "size": formatBytes(c.sizeBytes),
                 "safety": c.safety.rawValue, "detail": c.detail, "clean_command": c.commandLine ?? "empties the folder"]
            })
        case "clean":
            guard let ids = args["ids"] as? [String], !ids.isEmpty else { throw CleanError(message: "`ids` is required") }
            let dryRun = args["dry_run"] as? Bool ?? true
            let cacheIDs = ids.filter { $0.hasPrefix("cache:") }.map { String($0.dropFirst("cache:".count)) }
            let caches = cacheIDs.isEmpty ? [] : Caches.scan()
            let scan = ids.count == cacheIDs.count ? nil
                : currentScan(refresh: false, maxAge: dryRun ? MCPServer.scanMaxAge : MCPServer.cleanMaxAge)
            let candidates = scan.map { Candidates.compute($0, config: config) } ?? []
            var results: [[String: Any]] = []
            var freed: Int64 = 0
            let recheck = Recheck()
            for id in ids {
                if id.hasPrefix("cache:") {
                    guard let entry = caches.first(where: { "cache:\($0.id)" == id }) else {
                        results.append(["id": id, "ok": false, "message": "unknown or empty cache"]); continue
                    }
                    if Caches.imageEntryIDs.contains(entry.id) {
                        guard let images = Caches.imagesToRemove(entry.id) else {
                            results.append(["id": id, "ok": false, "message": "docker could not be queried; nothing removed"]); continue
                        }
                        if dryRun {
                            results.append(["id": id, "ok": true, "would_free_at_least": formatBytes(images.reduce(0) { $0 + $1.uniqueBytes }),
                                            "images": images.map { ["name": $0.name, "size": formatBytes($0.sizeBytes), "created": relativeAge($0.created)] }])
                        } else if args["confirm_images"] as? Bool != true {
                            results.append(["id": id, "ok": false,
                                            "message": "refused: removing Docker images needs confirm_images=true, after showing the user the dry run's list"])
                        } else {
                            let o = Caches.removeImages(images, entryID: entry.id)
                            freed += o.freedBytes
                            results.append(["id": id, "ok": o.ok, "freed": formatBytes(o.freedBytes), "message": o.message])
                        }
                        continue
                    }
                    if dryRun {
                        results.append(["id": id, "would_free": formatBytes(entry.sizeBytes), "how": entry.commandLine ?? "empty the folder",
                                        "ok": entry.canClean])
                    } else {
                        let o = Caches.clean(entry)
                        freed += o.freedBytes
                        results.append(["id": id, "ok": o.ok, "freed": formatBytes(o.freedBytes), "message": o.message])
                    }
                    continue
                }
                guard let c = candidates.first(where: { $0.id == id }) else {
                    results.append(["id": id, "ok": false, "message": "not a current cleanup candidate"]); continue
                }
                if dryRun {
                    var d = MCPServer.describe(c)
                    d["would_free"] = formatBytes(c.sizeBytes)
                    results.append(d)
                } else {
                    let o = Cleaner.clean(c, recheck: recheck)
                    freed += o.freedBytes
                    results.append(["id": id, "ok": o.ok, "freed": formatBytes(o.freedBytes), "message": o.message])
                }
            }
            if !dryRun, scan != nil { _ = Scanner().scan() }
            var answer: [String: Any] = ["dry_run": dryRun, "freed": formatBytes(freed), "results": results]
            if !dryRun { answer["tidied"] = MCPServer.tidied() }
            return MCPServer.json(answer)
        case "optimization_tips":
            return MCPServer.json(Optimizations.all(scan: ScanStore.load()).map { o -> [String: Any] in
                ["id": o.id, "title": o.title, "state": o.state.rawValue, "summary": o.summary, "detail": o.detail, "note": o.note]
            })
        default:
            throw CleanError(message: "unknown tool: \(name)")
        }
    }

    // MARK: Protocol

    public func handle(_ message: [String: Any]) -> [String: Any]? {
        guard let method = message["method"] as? String else { return nil }
        guard let id = message["id"] else { return nil }  // notification
        func result(_ value: Any) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": value] }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            return result([
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": Optimizations.mcpName, "title": "Balai", "version": MCPServer.version],
                "instructions": "Disk, memory and CPU hygiene for this development Mac. Check `dev_env_status` before heavy work. Use `cleanup_candidates` then `clean` (dry run first, and ask the user) to free disk space.",
            ])
        case "ping":
            return result([String: Any]())
        case "tools/list":
            return result(["tools": MCPServer.tools])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            do {
                let text = try call(name, params["arguments"] as? [String: Any] ?? [:])
                return result(["content": [["type": "text", "text": text]], "isError": false])
            } catch {
                return result(["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "method not found: \(method)"]]
        }
    }

    public func run() {
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty else { continue }
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                write(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "parse error"]])
                continue
            }
            if let response = handle(object) { write(response) }
        }
    }

    func write(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }
}
