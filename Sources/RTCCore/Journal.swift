import Foundation

/// One line of the action journal. A deletion is written twice with the same `id`:
/// before acting (`result == "started"`), then with the outcome. Readers keep the last line per id.
public struct JournalEntry: Codable, Identifiable, Hashable {
    public enum Kind: String, Codable {
        case branch, worktree, restore, folder, docker, run
        case backupExclude = "backup-exclude", backupInclude = "backup-include"
    }
    public var id: String
    public var date: Date
    public var kind: Kind
    public var repo: String
    public var branch: String?
    /// Commit the branch or worktree pointed to, enough to recreate the branch.
    public var tip: String?
    public var worktreePath: String?
    /// "started", "ok", or "failed: <message>".
    public var result: String
    /// For `restore` lines: the id of the deletion they undo.
    public var restores: String?
    /// Bytes freed (folders, docker, automatic runs).
    public var bytes: Int64?
    /// Free text: what an automatic run did, the docker command, ...
    public var note: String?

    public var succeeded: Bool { result == "ok" }
}

public enum Journal {
    /// Overridable so tests never write to the real journal.
    public static var path = Paths.home + "/Library/Logs/range-ta-chambre/actions.jsonl"
    private static let lock = NSLock()

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    public static func append(_ entry: JournalEntry) {
        lock.lock(); defer { lock.unlock() }
        guard var data = try? encoder().encode(entry) else { return }
        data.append(0x0A)
        let fm = FileManager.default
        try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: path) { fm.createFile(atPath: path, contents: nil) }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    /// Records the start of an action, runs it, records the outcome.
    static func record(kind: JournalEntry.Kind, repo: String, branch: String?, tip: String?, worktreePath: String?,
                       _ action: () -> (ok: Bool, message: String)) -> (ok: Bool, message: String) {
        var entry = JournalEntry(id: UUID().uuidString, date: Date(), kind: kind, repo: repo, branch: branch,
                                 tip: tip, worktreePath: worktreePath, result: "started")
        append(entry)
        let outcome = action()
        entry.date = Date()
        entry.result = outcome.ok ? "ok" : "failed: \(outcome.message)"
        append(entry)
        return outcome
    }

    /// Every entry, last line per id, newest first.
    public static func entries() -> [JournalEntry] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var byID: [String: JournalEntry] = [:]
        var order: [String] = []
        for line in text.split(separator: "\n") {
            guard let e = try? decoder.decode(JournalEntry.self, from: Data(line.utf8)) else { continue }
            if byID[e.id] == nil { order.append(e.id) }
            byID[e.id] = e
        }
        return order.compactMap { byID[$0] }.reversed()
    }

    /// Summaries of automatic tidy runs, newest first.
    public static func runs() -> [JournalEntry] { entries().filter { $0.kind == .run } }

    /// Branch deletions that succeeded and were not restored yet, newest first.
    public static func restorableBranches() -> [JournalEntry] {
        let all = entries()
        let restored = Set(all.filter { $0.kind == .restore && $0.succeeded }.compactMap(\.restores))
        return all.filter { $0.kind == .branch && $0.succeeded && $0.tip != nil && !restored.contains($0.id) }
    }

    /// Recreates a deleted branch at its recorded tip. Refuses when the name is taken.
    public static func restore(_ entry: JournalEntry) -> (ok: Bool, message: String) {
        guard entry.kind == .branch, let name = entry.branch, let tip = entry.tip else {
            return (false, "only deleted branches can be restored")
        }
        guard Paths.isRealDirectory(entry.repo) else { return (false, "repository \(entry.repo) is gone") }
        if Git.run(["show-ref", "--verify", "--quiet", "refs/heads/\(name)"], in: entry.repo, timeout: 5).ok {
            return (false, "a branch named \(name) already exists")
        }
        guard Git.run(["cat-file", "-e", "\(tip)^{commit}"], in: entry.repo, timeout: 5).ok else {
            return (false, "commit \(tip.prefix(10)) is no longer in the repository")
        }
        var line = JournalEntry(id: UUID().uuidString, date: Date(), kind: .restore, repo: entry.repo, branch: name,
                                tip: tip, worktreePath: nil, result: "started", restores: entry.id)
        append(line)
        let r = Git.run(["branch", name, tip], in: entry.repo, timeout: 10)
        let message = r.ok ? "restored \(name) at \(tip.prefix(10))" : r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        line.date = Date()
        line.result = r.ok ? "ok" : "failed: \(message)"
        append(line)
        return (r.ok, message)
    }
}
