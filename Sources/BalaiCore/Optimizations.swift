import Foundation

/// Minimal line-based TOML editing: enough to read and set `key = value` in a `[section]`.
enum TomlLite {
    private static func isHeader(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("["), t.hasSuffix("]"), !t.hasPrefix("[[") else { return nil }
        return String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
    }

    private static func keyValue(_ line: String, key: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix(key) else { return nil }
        let rest = t.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
        guard rest.hasPrefix("=") else { return nil }
        return rest.dropFirst().trimmingCharacters(in: .whitespaces)
    }

    static func value(section: String, key: String, in text: String) -> String? {
        var current = ""
        for line in text.components(separatedBy: "\n") {
            if let header = isHeader(line) { current = header; continue }
            if current == section, let v = keyValue(line, key: key) {
                return v.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
        }
        return nil
    }

    static func setting(section: String, key: String, rawValue: String, in text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        var current = "", headerIndex: Int?
        for (i, line) in lines.enumerated() {
            if let header = isHeader(line) {
                current = header
                if header == section { headerIndex = i }
                continue
            }
            if current == section, keyValue(line, key: key) != nil {
                lines[i] = "\(key) = \(rawValue)"
                return lines.joined(separator: "\n")
            }
        }
        if let headerIndex {
            lines.insert("\(key) = \(rawValue)", at: headerIndex + 1)
            return lines.joined(separator: "\n")
        }
        var result = text
        if !result.isEmpty && !result.hasSuffix("\n") { result += "\n" }
        if !result.isEmpty { result += "\n" }
        return result + "[\(section)]\n\(key) = \(rawValue)\n"
    }
}

public struct Optimization: Codable, Identifiable {
    public enum State: String, Codable { case applied, available, unavailable, info }
    public var id: String
    public var title: String
    public var summary: String
    public var detail: String
    public var state: State
    public var note: String = ""
    public var actionLabel: String?
    /// Text the user can copy (config snippet, instructions).
    public var snippet: String?
    /// When applied, the label of the action that reverts it (`apply("<id>:remove")`).
    public var removeLabel: String?
}

public enum Optimizations {
    public static let mcpName = "balai"
    /// Path of the `balai` binary; hosts set it (the app points to its bundled copy).
    public static var cliPath: String = {
        let path = Bundle.main.executablePath ?? CommandLine.arguments[0]
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }()

    /// A quarantined app opened in place runs from a random read-only copy
    /// (App Translocation): links or registrations to that path break, and Sparkle cannot update it.
    static var isTranslocated: Bool { cliPath.contains("/AppTranslocation/") }
    static let translocatedNote = "move the app to /Applications first"

    static var cargoConfig: String { "\(Paths.home)/.cargo/config.toml" }
    static var claudeSettings: String { "\(Paths.home)/.claude/settings.json" }
    static var sharedTargetDir: String { "\(Paths.home)/.cache/cargo-target" }
    static var cliLink: String { "\(Paths.home)/.local/bin/balai" }
    static let tmAttribute = "com.apple.metadata:com_apple_backup_excludeItem"

    public static let agentInstructions = """
        ## Machine hygiene (balai)
        - Before a heavy build, install or full test run, call the `dev_env_status` MCP tool. \
        If it reports warnings (low disk, memory pressure, high load, too many agents), wait or lower parallelism instead of piling on.
        - When a task is merged, remove its worktree with `git worktree remove` instead of leaving it behind. \
        `cleanup_candidates` lists what is already finished.
        - Reuse existing dependency and build folders; do not create extra copies of `node_modules`, `target` or virtualenvs.
        """

    static func read(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

    static func write(_ text: String, to path: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if fm.fileExists(atPath: path) {
            let backup = path + ".balai-backup"
            try? fm.removeItem(atPath: backup)
            try fm.copyItem(atPath: path, toPath: backup)
        }
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    static func artifactPaths(_ scan: ScanResult?) -> [String] {
        guard let scan else { return [] }
        return scan.projects.flatMap { p in
            p.artifacts.map(\.path) + p.worktrees.flatMap { $0.artifacts.map(\.path) }
        }.filter { FileManager.default.fileExists(atPath: $0) }
    }

    static func isExcludedFromBackup(_ path: String) -> Bool {
        getxattr(path, tmAttribute, nil, 0, 0, 0) >= 0
    }

    /// What `tmutil addexclusion` writes: the binary plist of the string "com.apple.backupd".
    static let tmExcludeValue: Data = try! PropertyListSerialization.data(
        fromPropertyList: "com.apple.backupd", format: .binary, options: 0)

    /// Sets the sticky Time Machine exclusion directly. `tmutil addexclusion` takes about
    /// 10 s per folder on this machine (it waits on backupd), which made a few dozen
    /// folders run for minutes. Returns nil on success, the error otherwise.
    static func excludeFromBackup(_ path: String) -> String? {
        let status = tmExcludeValue.withUnsafeBytes {
            setxattr(path, tmAttribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        return status == 0 ? nil : String(cString: strerror(errno))
    }

    /// Removes the sticky exclusion, so the folder is backed up again. nil on success.
    static func includeInBackup(_ path: String) -> String? {
        guard isExcludedFromBackup(path) else { return nil }
        return removexattr(path, tmAttribute, XATTR_NOFOLLOW) == 0 ? nil : String(cString: strerror(errno))
    }

    static func claudeMCPRegistered() -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: "\(Paths.home)/.claude.json")),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any] else { return false }
        return servers[mcpName] != nil || servers[Legacy.name] != nil  // registered before the rename
    }

    public static func all(scan: ScanResult?) -> [Optimization] {
        var list: [Optimization] = []
        let fm = FileManager.default
        let mcpSnippet = """
            {
              "mcpServers": {
                "\(mcpName)": { "command": "\(cliPath)", "args": ["mcp"] }
              }
            }
            """

        // MCP server
        let hasClaude = Shell.which("claude") != nil
        let registered = claudeMCPRegistered()
        list.append(Optimization(
            id: "mcp-claude", title: "Give coding agents eyes on the machine",
            summary: "Register the balai MCP server in Claude Code (user scope).",
            detail: "Agents get `dev_env_status` (disk, RAM, load, running agents and your limits), `list_projects`, `cleanup_candidates`, `list_caches` and a dry-run-first `clean` tool. For other clients, copy the JSON snippet.",
            state: registered ? .applied : (hasClaude && !isTranslocated) ? .available : .unavailable,
            note: registered ? "registered" : !hasClaude ? "`claude` CLI not found" : isTranslocated ? translocatedNote : "",
            actionLabel: "Register in Claude Code", snippet: mcpSnippet))

        list.append(Optimization(
            id: "agent-instructions", title: "Teach agents some manners",
            summary: "A paragraph for your CLAUDE.md / AGENTS.md so agents check the machine before heavy work.",
            detail: "Paste it in `~/.claude/CLAUDE.md` for every project, or in a repository's own instructions file.",
            state: .info, snippet: agentInstructions))

        // CLI
        let linkTarget = try? fm.destinationOfSymbolicLink(atPath: cliLink)
        list.append(Optimization(
            id: "cli-link", title: "Install the `balai` command",
            summary: "Symlink the CLI into ~/.local/bin.",
            detail: "`balai scan`, `balai todo`, `balai clean`, `balai caches`, `balai status` from any terminal or script.",
            state: linkTarget == cliPath ? .applied : isTranslocated ? .unavailable : .available,
            note: isTranslocated ? translocatedNote : linkTarget.map { $0 == cliPath ? "" : "currently points to \($0)" } ?? "",
            actionLabel: "Install"))

        // Rust
        if fm.fileExists(atPath: "\(Paths.home)/.cargo") {
            let config = read(cargoConfig)
            let target = TomlLite.value(section: "build", key: "target-dir", in: config)
            list.append(Optimization(
                id: "cargo-shared-target", title: "One Cargo target directory for every worktree",
                summary: "Set `build.target-dir` so worktrees and clones stop rebuilding and storing the same crates.",
                detail: "Each agent worktree of a Rust project otherwise grows its own multi-gigabyte `target/`. Trade-offs: concurrent builds wait on one lock, and scripts that expect `./target/...` need `CARGO_TARGET_DIR` or `cargo metadata`. Cargo never garbage-collects that directory, so it keeps growing (hundreds of GB is common): Balai lists it under Caches > Rust, where the `incremental` part can be cleaned safely.",
                state: target != nil ? .applied : .available,
                note: target.map { "target-dir = \($0). Grows without limit: see Caches > Rust." } ?? "",
                actionLabel: "Set to ~/.cache/cargo-target"))

            let wrapper = TomlLite.value(section: "build", key: "rustc-wrapper", in: config)
            let sccache = Shell.which("sccache")
            list.append(Optimization(
                id: "cargo-sccache", title: "Share compiled crates with sccache",
                summary: "Use sccache as `rustc-wrapper`: every worktree keeps its own target, but compilation is cached once.",
                detail: "A softer alternative to a shared target directory: faster cold builds in fresh worktrees, no lock contention. It does not shrink `target/` folders.",
                state: wrapper != nil ? .applied : sccache != nil ? .available : .unavailable,
                note: wrapper.map { "rustc-wrapper = \($0)" } ?? (sccache == nil ? "install it first: brew install sccache" : ""),
                actionLabel: "Enable"))

            let debug = TomlLite.value(section: "profile.dev", key: "debug", in: config)
            list.append(Optimization(
                id: "cargo-lean-debug", title: "Leaner Rust debug builds",
                summary: "Set `profile.dev.debug = \"line-tables-only\"` globally.",
                detail: "Keeps file and line numbers in backtraces but drops variable-level debug info, which typically shrinks `target/debug` a lot and speeds up linking. Projects that set their own value keep it.",
                state: debug != nil ? .applied : .available, note: debug.map { "debug = \($0)" } ?? "",
                actionLabel: "Apply"))
        }

        // Git
        let prune = Shell.run("git", ["config", "--global", "--get", "fetch.prune"], timeout: 5).trimmed
        list.append(Optimization(
            id: "git-fetch-prune", title: "Let git forget deleted remote branches",
            summary: "Set `fetch.prune = true` globally.",
            detail: "After a PR is merged and its branch deleted, the next fetch drops the remote-tracking ref. That is how finished branches and worktrees get detected even without GitHub access.",
            state: prune == "true" ? .applied : .available, actionLabel: "Apply"))

        // Claude Code retention
        if fm.fileExists(atPath: "\(Paths.home)/.claude") {
            let settings = (try? JSONSerialization.jsonObject(with: Data(read(claudeSettings).utf8))) as? [String: Any]
            let days = settings?["cleanupPeriodDays"] as? Int
            list.append(Optimization(
                id: "claude-retention", title: "Shorter Claude Code session retention",
                summary: "Set `cleanupPeriodDays` to 14 in ~/.claude/settings.json.",
                detail: "Claude Code keeps transcripts and file checkpoints for 30 days by default. With several agents a day that reaches gigabytes. The file is rewritten with sorted keys; a `.balai-backup` copy is kept.",
                state: days != nil ? .applied : .available, note: days.map { "\($0) days" } ?? "default: 30 days",
                actionLabel: "Set to 14 days"))
        }

        // Time Machine
        let artifacts = artifactPaths(scan)
        if !artifacts.isEmpty {
            let excluded = artifacts.filter(isExcludedFromBackup).count
            list.append(Optimization(
                id: "tm-exclude", title: "Keep build folders out of Time Machine",
                summary: "Exclude the \(artifacts.count) dependency and build folders found by the last scan from backups.",
                detail: "Backing up `node_modules` and `target` costs CPU, I/O and backup space for files that are regenerated anyway. Tags each folder with the same sticky exclusion `tmutil addexclusion` sets; new folders need a new pass.",
                state: excluded == artifacts.count ? .applied : .available,
                note: "\(excluded)/\(artifacts.count) excluded", actionLabel: "Exclude them"))
        }

        // Whole projects that can be cloned again
        if let scan {
            let git = scan.projects.filter { $0.backup != nil }
            let candidates = git.filter { $0.backup?.level == .recoverable && !Backup.isExcluded($0.path) }
            let excluded = git.filter { Backup.isExcluded($0.path) }
            let stale = Backup.staleExclusions(scan)
            let saved = candidates.reduce(Int64(0)) { $0 + Backup.savedBytes($1) }
            var notes: [String] = []
            if !excluded.isEmpty { notes.append("\(excluded.count) excluded") }
            if !stale.isEmpty { notes.append("\(stale.count) excluded but with local-only work") }
            list.append(Optimization(
                id: "tm-projects", title: "Keep clonable projects out of Time Machine",
                summary: candidates.isEmpty
                    ? "No other project is fully recoverable from its remote right now."
                    : "\(candidates.count) project\(candidates.count == 1 ? " is" : "s are") fully pushed and could be cloned again: \(formatBytes(saved)) less to back up.",
                detail: "Excluding a whole project also drops what exists only on this Mac: uncommitted changes, unpushed commits and branches, stashes, and ignored files such as .env or local databases. Each project is checked for those first; projects without a remote are never proposed.",
                state: .available, note: notes.joined(separator: " · "),
                actionLabel: "Review projects…"))
        }

        // Automatic tidying without the app open
        let agentInstalled = fm.fileExists(atPath: AutoTidy.agentPath)
        let autoOn = BalaiConfig.load().autoTidy
        list.append(Optimization(
            id: "auto-tidy-agent", title: "Keep it tidy while the app is closed",
            summary: "A LaunchAgent runs `balai auto` every day at 11:00.",
            detail: "It does the same narrow, journaled clean as the app's automatic mode, and nothing at all unless “Keep it tidy automatically” is on in Settings. Output goes to ~/Library/Logs/balai/auto.log.",
            state: agentInstalled ? .applied : .available,
            note: agentInstalled ? (autoOn ? "installed" : "installed, but automatic tidying is off") : "",
            actionLabel: "Install", removeLabel: "Remove"))

        // npm -> pnpm
        if let scan {
            let npmProjects = scan.projects.filter { fm.fileExists(atPath: $0.path + "/package-lock.json") }
            if !npmProjects.isEmpty {
                let bytes = npmProjects.flatMap(\.artifacts).filter { $0.name == "node_modules" }.reduce(Int64(0)) { $0 + $1.sizeBytes }
                list.append(Optimization(
                    id: "pnpm", title: "npm copies, pnpm links",
                    summary: "\(npmProjects.count) project\(npmProjects.count == 1 ? " uses" : "s use") npm, with \(formatBytes(bytes)) of node_modules.",
                    detail: "pnpm keeps one copy of each package version in a global store and hardlinks it into projects, so ten worktrees of the same repo cost about the size of one. Migrate with `pnpm import`.",
                    state: .info, note: npmProjects.prefix(5).map(\.name).joined(separator: ", ")))
            }
        }
        return list
    }

    /// Applies one optimization and returns a short description of what changed.
    public static func apply(_ id: String, scan: ScanResult?) throws -> String {
        func setCargo(_ section: String, _ key: String, _ raw: String) throws -> String {
            let config = read(cargoConfig)
            if let existing = TomlLite.value(section: section, key: key, in: config) {
                return "\(key) is already set to \(existing)"
            }
            try write(TomlLite.setting(section: section, key: key, rawValue: raw, in: config), to: cargoConfig)
            return "set \(section).\(key) = \(raw) in \(Paths.tilde(cargoConfig))"
        }
        if id == "tm-projects" {
            throw CleanError(message: "pick projects in the app's Optimizations screen, or use `balai backup exclude <path>`")
        }
        if ["mcp-claude", "cli-link"].contains(id), isTranslocated {
            throw CleanError(message: "the app runs from a temporary copy; \(translocatedNote)")
        }
        switch id {
        case "mcp-claude":
            let r = Shell.run("claude", ["mcp", "add", "--scope", "user", mcpName, "--", cliPath, "mcp"], timeout: 30)
            guard r.ok else { throw CleanError(message: (r.stderr + r.stdout).trimmingCharacters(in: .whitespacesAndNewlines)) }
            return "registered \(mcpName) in Claude Code; restart running sessions to load it"
        case "cli-link":
            let fm = FileManager.default
            try fm.createDirectory(atPath: (cliLink as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if (try? fm.destinationOfSymbolicLink(atPath: cliLink)) != nil { try fm.removeItem(atPath: cliLink) }
            guard !fm.fileExists(atPath: cliLink) else { throw CleanError(message: "\(cliLink) exists and is not a symlink") }
            try fm.createSymbolicLink(atPath: cliLink, withDestinationPath: cliPath)
            return "linked \(Paths.tilde(cliLink)) to \(cliPath)"
        case "cargo-shared-target":
            return try setCargo("build", "target-dir", "\"\(sharedTargetDir)\"")
        case "cargo-sccache":
            guard let sccache = Shell.which("sccache") else { throw CleanError(message: "sccache is not installed") }
            return try setCargo("build", "rustc-wrapper", "\"\(sccache)\"")
        case "cargo-lean-debug":
            return try setCargo("profile.dev", "debug", "\"line-tables-only\"")
        case "git-fetch-prune":
            let r = Shell.run("git", ["config", "--global", "fetch.prune", "true"], timeout: 5)
            guard r.ok else { throw CleanError(message: r.stderr) }
            return "set fetch.prune = true"
        case "claude-retention":
            let text = read(claudeSettings)
            var settings: [String: Any] = [:]
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let parsed = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                    throw CleanError(message: "settings.json is not a JSON object")
                }
                settings = parsed
            }
            settings["cleanupPeriodDays"] = 14
            let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try write(String(decoding: data, as: UTF8.self) + "\n", to: claudeSettings)
            return "set cleanupPeriodDays = 14"
        case "tm-exclude":
            let pending = artifactPaths(scan).filter { !isExcludedFromBackup($0) }
            let failures = pending.compactMap { path in excludeFromBackup(path).map { "\(Paths.tilde(path)): \($0)" } }
            if !failures.isEmpty {
                let shown = failures.prefix(5).joined(separator: "; ")
                throw CleanError(message: "excluded \(pending.count - failures.count) of \(pending.count) folders; failed: \(shown)"
                                 + (failures.count > 5 ? " and \(failures.count - 5) more" : ""))
            }
            return "excluded \(pending.count) folders from Time Machine"
        case "auto-tidy-agent":
            let fm = FileManager.default
            try fm.createDirectory(atPath: (AutoTidy.agentPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try fm.createDirectory(atPath: "\(Paths.home)/Library/Logs/balai", withIntermediateDirectories: true)
            try AutoTidy.launchAgentPlist(cliPath: cliPath).write(to: URL(fileURLWithPath: AutoTidy.agentPath), options: .atomic)
            _ = Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(AutoTidy.agentLabel)"], timeout: 10)
            let r = Shell.run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", AutoTidy.agentPath], timeout: 10)
            guard r.ok else { throw CleanError(message: "launchctl: " + r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return "installed \(Paths.tilde(AutoTidy.agentPath)); runs daily at 11:00"
        case "auto-tidy-agent:remove":
            _ = Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(AutoTidy.agentLabel)"], timeout: 10)
            if FileManager.default.fileExists(atPath: AutoTidy.agentPath) { try FileManager.default.removeItem(atPath: AutoTidy.agentPath) }
            return "removed the daily automatic tidy"
        default:
            throw CleanError(message: "nothing to apply for \(id)")
        }
    }
}
