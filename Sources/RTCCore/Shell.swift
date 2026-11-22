import Foundation

public struct ShellResult {
    public let status: Int32
    public let stdout: String
    public let stderr: String
    public var ok: Bool { status == 0 }
    public var trimmed: String { stdout.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var lines: [String] { stdout.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) }
}

/// Small blocking process runner. GUI apps get a bare PATH from launchd, so we
/// extend it with the usual developer tool locations.
public enum Shell {
    public static let path: String = {
        let home = NSHomeDirectory()
        let extra = [
            "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin",
            "\(home)/.local/bin", "\(home)/.cargo/bin", "\(home)/.orbstack/bin",
            "\(home)/Library/pnpm", "\(home)/.bun/bin", "\(home)/go/bin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        var parts = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        for p in extra where !parts.contains(p) { parts.append(p) }
        return parts.joined(separator: ":")
    }()

    private static var whichCache: [String: String?] = [:]
    private static let lock = NSLock()

    public static func which(_ tool: String) -> String? {
        if tool.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: tool) ? tool : nil }
        lock.lock()
        if let cached = whichCache[tool] { lock.unlock(); return cached }
        lock.unlock()
        var found: String?
        for dir in path.split(separator: ":") {
            let candidate = "\(dir)/\(tool)"
            if FileManager.default.isExecutableFile(atPath: candidate) { found = candidate; break }
        }
        lock.lock(); whichCache[tool] = found; lock.unlock()
        return found
    }

    @discardableResult
    public static func run(
        _ tool: String, _ args: [String], cwd: String? = nil,
        timeout: TimeInterval = 30, stdin: String? = nil
    ) -> ShellResult {
        guard let exe = which(tool) else {
            return ShellResult(status: 127, stdout: "", stderr: "\(tool): not found")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = args
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GH_PROMPT_DISABLED"] = "1"
        env["NO_COLOR"] = "1"
        env["LC_ALL"] = "C"
        process.environment = env

        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let input = Pipe()
        process.standardInput = stdin == nil ? FileHandle.nullDevice : input

        do { try process.run() } catch {
            return ShellResult(status: 126, stdout: "", stderr: "\(error)")
        }
        if let stdin {
            input.fileHandleForWriting.write(Data(stdin.utf8))
            try? input.fileHandleForWriting.close()
        }

        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .utility)
        group.enter()
        queue.async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter()
        queue.async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }

        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        queue.asyncAfter(deadline: .now() + timeout, execute: killer)
        process.waitUntilExit()
        killer.cancel()
        group.wait()

        return ShellResult(
            status: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self))
    }
}

public enum Paths {
    public static let home = NSHomeDirectory()
    public static var cacheDir: String { "\(home)/Library/Caches/range-ta-chambre" }
    public static var configDir: String { "\(home)/.config/range-ta-chambre" }

    public static func expand(_ path: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst(1) }
        return path
    }

    public static func tilde(_ path: String) -> String {
        path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    public static func isRealDirectory(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    public static func mtime(_ path: String) -> Date? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
    }

    /// On-disk size via `du`, which is faster than walking with FileManager and
    /// counts hardlinked files (pnpm) once per directory.
    public static func diskUsage(_ path: String) -> Int64 {
        let r = Shell.run("/usr/bin/du", ["-sk", path], timeout: 180)
        guard let first = r.stdout.split(whereSeparator: { $0 == "\t" || $0 == " " }).first,
              let kb = Int64(first) else { return 0 }
        return kb * 1024
    }
}

public func formatBytes(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    formatter.allowsNonnumericFormatting = false
    return formatter.string(fromByteCount: bytes)
}

public func relativeAge(_ date: Date?, now: Date = Date()) -> String {
    guard let date else { return "unknown" }
    let days = Int(now.timeIntervalSince(date) / 86400)
    switch days {
    case ..<1: return "today"
    case 1: return "yesterday"
    case ..<60: return "\(days) days ago"
    case ..<730: return "\(days / 30) months ago"
    default: return "\(days / 365) years ago"
    }
}
