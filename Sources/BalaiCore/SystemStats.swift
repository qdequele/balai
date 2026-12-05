import Darwin
import Foundation

public struct ProcInfo: Codable, Identifiable, Hashable {
    public var pid: Int
    public var ppid: Int
    public var rssBytes: Int64
    public var cpu: Double
    public var args: String
    public var id: Int { pid }

    public var name: String {
        if let range = args.range(of: ".app/") {
            return (String(args[..<range.lowerBound]) as NSString).lastPathComponent
        }
        let first = args.split(separator: " ").first.map(String.init) ?? args
        return (first as NSString).lastPathComponent
    }

    /// For a process launched from an app bundle's `Contents/MacOS/`: the bundle name and the
    /// executable name. Helpers (`Contents/Frameworks/...`, `Contents/Helpers/...`) return nil.
    var appExecutable: (bundle: String, exe: String)? {
        guard let range = args.range(of: ".app/Contents/MacOS/") else { return nil }
        let bundle = (String(args[..<range.lowerBound]) as NSString).lastPathComponent + ".app"
        let rest = args[range.upperBound...]
        let exe = rest.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        // The first `.app/` must be the one hosting the executable, not an outer bundle.
        guard !String(args[..<range.lowerBound]).contains(".app/") else { return nil }
        return (bundle, exe)
    }

    /// Arguments after the executable (best effort: paths with spaces only occur in app bundles).
    var arguments: [String] {
        if let range = args.range(of: ".app/Contents/MacOS/") {
            return args[range.upperBound...].split(separator: " ").dropFirst().map(String.init)
        }
        return args.split(separator: " ").dropFirst().map(String.init)
    }

    var agentName: String? {
        if let app = appExecutable {
            // Claude Code bundled by the Claude desktop app (`.../claude-code/<v>/<h>/claude.app`)
            // or by its own installer (`ClaudeCode.app`). The desktop app itself is `Claude.app/.../Claude`.
            if app.exe == "claude", app.bundle == "claude.app" || app.bundle == "ClaudeCode.app" { return "Claude Code" }
            return nil
        }
        if args.contains(".app/") { return nil }  // app helpers, renderers, wrappers
        let exe = name.lowercased()
        let known = ["claude": "Claude Code", "codex": "Codex", "cursor-agent": "Cursor Agent",
                     "gemini": "Gemini CLI", "aider": "Aider", "opencode": "opencode", "amp": "Amp", "goose": "Goose"]
        if let hit = known[exe] { return hit }
        let head = String(args.prefix(300))
        if head.contains("/claude/versions/") || head.contains("claude-code/cli.js") { return "Claude Code" }
        if head.contains("@openai/codex") { return "Codex" }
        if head.contains("@google/gemini-cli") { return "Gemini CLI" }
        return nil
    }

    /// Agent processes that are plumbing rather than a session: Claude Code's background
    /// daemon, its PTY hosts and pre-warmed spares, and non-interactive subcommands.
    var isAgentHelper: Bool {
        let a = arguments
        if a.contains(where: { ["--bg-pty-host", "--bg-spare"].contains($0) }) { return true }
        guard let sub = a.first else { return false }
        return ["daemon", "bg-pty-host", "bg-spare", "agents", "mcp", "doctor", "update"].contains(sub)
    }

    /// JavaScript launch shims (`node .../cli.js`) that exec the real agent as a child.
    var isScriptShim: Bool { ["node", "bun", "deno"].contains(name.lowercased()) }
}

/// A coding agent process together with everything it spawned.
public struct AgentSession: Codable, Identifiable, Hashable {
    public var pid: Int
    public var agent: String
    public var cwd: String?
    public var processCount: Int
    public var rssBytes: Int64
    public var cpu: Double
    public var heaviestChild: String?
    /// The app or tool that started the session (for example "Claude" for the desktop app).
    public var launcher: String?
    public var id: Int { pid }
}

public struct SystemSnapshot: Codable {
    public var date = Date()
    public var diskTotal: Int64 = 0
    public var diskFree: Int64 = 0
    public var memTotal: Int64 = 0
    public var memUsed: Int64 = 0
    public var swapUsed: Int64 = 0
    public var memoryPressure = "normal"
    public var load1 = 0.0
    public var load5 = 0.0
    public var cores = 1
    public var agents: [AgentSession] = []
    public var topProcesses: [ProcInfo] = []
    /// Limits from the config that are currently exceeded.
    public var warnings: [String] = []

    public init() {}

    public var loadPerCore: Double { load1 / Double(max(cores, 1)) }
    public var ok: Bool { warnings.isEmpty }
}

public enum SystemStats {
    static func sysctlValue<T>(_ name: String, _ initial: T) -> T? {
        var value = initial
        var size = MemoryLayout<T>.size
        let status = withUnsafeMutablePointer(to: &value) { sysctlbyname(name, $0, &size, nil, 0) }
        return status == 0 ? value : nil
    }

    static func processes() -> [ProcInfo] {
        let r = Shell.run("/bin/ps", ["-axo", "pid=,ppid=,rss=,pcpu=,args="], timeout: 10)
        return r.lines.compactMap { line in
            let f = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard f.count == 5, let pid = Int(f[0]), let ppid = Int(f[1]), let rss = Int64(f[2]) else { return nil }
            return ProcInfo(pid: pid, ppid: ppid, rssBytes: rss * 1024, cpu: Double(f[3]) ?? 0, args: String(f[4]))
        }
    }

    static func workingDirectories(of pids: [Int]) -> [Int: String] {
        guard !pids.isEmpty else { return [:] }
        let r = Shell.run("/usr/sbin/lsof", ["-a", "-d", "cwd", "-Fn", "-p", pids.map(String.init).joined(separator: ",")], timeout: 10)
        var result: [Int: String] = [:]
        var current: Int?
        for line in r.lines {
            if line.hasPrefix("p") { current = Int(line.dropFirst()) }
            else if line.hasPrefix("n"), let pid = current { result[pid] = String(line.dropFirst()) }
        }
        return result
    }

    /// One session per agent process that is not plumbing. A session nested in another
    /// (a sub-agent started by an agent) is its own session, and its processes are
    /// counted only there, never again in the parent's totals.
    /// Working directories of every process this user can see (one `lsof` pass).
    public static func allWorkingDirectories() -> [String] {
        let r = Shell.run("/usr/sbin/lsof", ["-w", "-a", "-d", "cwd", "-Fn"], timeout: 20)
        return Array(Set(r.lines.filter { $0.hasPrefix("n/") }.map { String($0.dropFirst()) }))
    }

    static func agentSessions(from procs: [ProcInfo], cwds lookup: (([Int]) -> [Int: String])? = nil) -> [AgentSession] {
        let byPid = Dictionary(procs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var children: [Int: [ProcInfo]] = [:]
        for p in procs { children[p.ppid, default: []].append(p) }
        func isSession(_ p: ProcInfo) -> Bool {
            guard let agent = p.agentName, !p.isAgentHelper else { return false }
            // A script shim and the native agent it execs are one session.
            if let parent = byPid[p.ppid], parent.agentName == agent, parent.isScriptShim, !parent.isAgentHelper { return false }
            return true
        }
        let roots = procs.filter(isSession)
        let rootPids = Set(roots.map(\.pid))
        let cwds = (lookup ?? workingDirectories)(roots.map(\.pid))

        func launcher(of p: ProcInfo) -> String? {
            var current = byPid[p.ppid], depth = 0
            while let c = current, depth < 6, c.pid > 1 {
                if c.agentName != nil, c.isAgentHelper { return "\(c.agentName!) background" }
                if c.agentName == nil, let app = c.appExecutable { return (app.bundle as NSString).deletingPathExtension }
                current = byPid[c.ppid]; depth += 1
            }
            return nil
        }

        return roots.map { root in
            var stack = [root], count = 0
            var rss: Int64 = 0, cpu = 0.0
            var heaviest: ProcInfo?
            var seen = Set<Int>()
            while let p = stack.popLast() {
                guard seen.insert(p.pid).inserted else { continue }
                count += 1; rss += p.rssBytes; cpu += p.cpu
                if p.pid != root.pid, p.rssBytes > (heaviest?.rssBytes ?? 0) { heaviest = p }
                // Nested sessions are reported on their own.
                stack += (children[p.pid] ?? []).filter { !rootPids.contains($0.pid) }
            }
            return AgentSession(
                pid: root.pid, agent: root.agentName ?? "agent", cwd: cwds[root.pid], processCount: count,
                rssBytes: rss, cpu: cpu,
                heaviestChild: heaviest.map { "\($0.name) (\(formatBytes($0.rssBytes)))" },
                launcher: launcher(of: root))
        }.sorted { $0.rssBytes > $1.rssBytes }
    }

    public static func snapshot(config: BalaiConfig = .load(), includeProcesses: Bool = true) -> SystemSnapshot {
        var s = SystemSnapshot()
        let home = URL(fileURLWithPath: Paths.home)
        if let v = try? home.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]) {
            s.diskTotal = Int64(v.volumeTotalCapacity ?? 0)
            s.diskFree = v.volumeAvailableCapacityForImportantUsage ?? 0
        }

        s.memTotal = Int64(ProcessInfo.processInfo.physicalMemory)
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            let page = Int64(sysconf(_SC_PAGESIZE))
            s.memUsed = (Int64(vm.active_count) + Int64(vm.wire_count) + Int64(vm.compressor_page_count)) * page
        }
        if let swap = sysctlValue("vm.swapusage", xsw_usage()) { s.swapUsed = Int64(swap.xsu_used) }
        if let level = sysctlValue("kern.memorystatus_vm_pressure_level", Int32(1)) {
            s.memoryPressure = level >= 4 ? "critical" : level >= 2 ? "warning" : "normal"
        }

        var loads = [Double](repeating: 0, count: 3)
        getloadavg(&loads, 3)
        s.load1 = loads[0]; s.load5 = loads[1]
        s.cores = ProcessInfo.processInfo.activeProcessorCount

        if includeProcesses {
            let procs = processes()
            s.agents = agentSessions(from: procs)
            s.topProcesses = Array(procs.sorted { $0.rssBytes > $1.rssBytes }.prefix(15))
        }

        let freeGB = Double(s.diskFree) / 1e9
        if freeGB < Double(config.minFreeDiskGB) {
            s.warnings.append(String(format: "Only %.0f GB free on disk (limit: %d GB). Clean up before installing or building.", freeGB, config.minFreeDiskGB))
        }
        if s.memoryPressure != "normal" {
            s.warnings.append("Memory pressure is \(s.memoryPressure), \(formatBytes(s.swapUsed)) of swap in use. Avoid starting heavy builds.")
        }
        if s.loadPerCore > config.maxLoadPerCore {
            s.warnings.append(String(format: "CPU load is %.1f on %d cores (limit: %.1f per core). Wait or reduce build parallelism.", s.load1, s.cores, config.maxLoadPerCore))
        }
        if s.agents.count > config.maxAgentSessions {
            s.warnings.append("\(s.agents.count) coding agent sessions are running (limit: \(config.maxAgentSessions)).")
        }
        return s
    }
}
