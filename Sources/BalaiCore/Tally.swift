import Foundation

/// Running total of the bytes every cleanup freed, shared by the app, `balai` and the MCP server.
/// Every path that deletes something reports to `Tally.add`, so the count does not depend on
/// which of the three did the work.
public struct Tally: Codable, Equatable {
    public var totalBytes: Int64 = 0
    /// Cleanups that freed something (one folder, one worktree, one cache, one Docker prune).
    public var cleanups = 0
    /// When counting started.
    public var since = Date()

    public init(totalBytes: Int64 = 0, cleanups: Int = 0, since: Date = Date()) {
        self.totalBytes = totalBytes; self.cleanups = cleanups; self.since = since
    }

    /// Overridable so tests never write to the real count.
    public static var path = Paths.configDir + "/tally.json"

    private static func coders() -> (JSONEncoder, JSONDecoder) {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return (e, d)
    }

    /// What the journal already knows, for installs that cleaned before the count existed:
    /// automatic runs (their summary line covers their folders and Docker prunes) and
    /// confirmed Docker image removals. Manual cleanups of that time were never recorded.
    static func fromJournal() -> Tally {
        let past = Journal.entries().filter { e in
            guard let bytes = e.bytes, bytes > 0 else { return false }
            return e.kind == .run || (e.kind == .docker && !(e.note ?? "").hasPrefix("docker "))
        }
        return Tally(totalBytes: past.reduce(0) { $0 + ($1.bytes ?? 0) }, cleanups: past.count,
                     since: past.map(\.date).min() ?? Date())
    }

    public static func load() -> Tally {
        guard let data = FileManager.default.contents(atPath: path), !data.isEmpty,
              let tally = try? coders().1.decode(Tally.self, from: data) else { return fromJournal() }
        return tally
    }

    /// Adds freed bytes and returns the total before and after. The file is locked for the
    /// read and the write, because the app and a scheduled `balai auto` can clean at the same time.
    @discardableResult
    public static func add(_ bytes: Int64) -> (before: Int64, after: Int64) {
        guard bytes > 0 else { let total = load().totalBytes; return (total, total) }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let fd = open(path, O_RDWR | O_CREAT, 0o644)
        guard fd >= 0 else { let total = load().totalBytes; return (total, total) }
        defer { close(fd) }
        flock(fd, LOCK_EX)
        defer { flock(fd, LOCK_UN) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let (encoder, decoder) = coders()
        let existing = (try? handle.readToEnd()) ?? nil
        var tally = existing.flatMap { try? decoder.decode(Tally.self, from: $0) } ?? fromJournal()
        let before = tally.totalBytes
        let (sum, overflow) = before.addingReportingOverflow(bytes)
        tally.totalBytes = overflow ? .max : sum
        tally.cleanups += 1
        guard let data = try? encoder.encode(tally) else { return (before, before) }
        // Written over the old content, then cut to length: the file never sits empty.
        try? handle.seek(toOffset: 0)
        try? handle.write(contentsOf: data)
        try? handle.truncate(atOffset: UInt64(data.count))
        return (before, tally.totalBytes)
    }

    /// Counts what a cleanup freed (partial cleanups included) and hands the outcome back.
    static func counting(_ outcome: CleanOutcome) -> CleanOutcome {
        add(outcome.freedBytes)
        return outcome
    }
}

/// The steps of the count: 1 GB, 10 GB, 100 GB, 1 TB ... up to 1 EB, in the decimal units
/// `formatBytes` uses. An `Int64` holds about 9.2 EB, so 1 EB is the last step.
public enum Milestones {
    public static let steps: [Int64] = (0...9).map { power in (0..<power).reduce(Int64(1_000_000_000)) { value, _ in value * 10 } }

    public static func label(_ step: Int64) -> String {
        let units = ["GB", "TB", "PB", "EB"]
        var value = step / 1_000_000_000, unit = 0
        while value >= 1000, unit < units.count - 1 { value /= 1000; unit += 1 }
        return "\(value) \(units[unit])"
    }

    /// Highest step reached with this total.
    public static func reached(_ bytes: Int64) -> Int64? { steps.last { $0 <= bytes } }
    public static func next(_ bytes: Int64) -> Int64? { steps.first { $0 > bytes } }

    /// 0...1 on the way to the next step.
    public static func progress(_ bytes: Int64) -> Double {
        guard let next = next(bytes) else { return 1 }
        return min(1, max(0, Double(bytes) / Double(next)))
    }

    /// Highest step passed when the total went from `before` to `after`.
    public static func crossed(from before: Int64, to after: Int64) -> Int64? {
        steps.last { $0 > before && $0 <= after }
    }

    /// One line to celebrate a step, nil when none was passed.
    public static func celebration(from before: Int64, to after: Int64) -> String? {
        crossed(from: before, to: after).map { step in
            "Nouveau palier : \(label(step)) rangés !" + (next(after).map { " Next step: \(label($0))." } ?? "")
        }
    }
}
