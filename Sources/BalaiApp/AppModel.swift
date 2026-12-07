import AppKit
import BalaiCore
import SwiftUI
import UserNotifications

enum SidebarItem: String, CaseIterable, Identifiable {
    case overview, tidy, projects, caches, agents, tips
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return "Overview"
        case .tidy: return "Tidy"
        case .projects: return "Projects"
        case .caches: return "Caches"
        case .agents: return "Agents"
        case .tips: return "Setup"
        }
    }
    /// Compact label for the toolbar's segmented control.
    var shortTitle: String {
        switch self {
        case .tips: return "Setup"
        default: return title
        }
    }
    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .tidy: return "sparkles"
        case .projects: return "folder"
        case .caches: return "shippingbox"
        case .agents: return "cpu"
        case .tips: return "wand.and.stars"
        }
    }
}

func background<T>(_ work: @escaping () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
    }
}

struct Notice: Identifiable {
    let id = UUID()
    var title: String
    var details: [String] = []
    var isError = false
}

@MainActor
final class AppModel: ObservableObject {
    /// `--demo` or `BALAI_DEMO=1`: a fictional machine for screenshots. Nothing is read from or
    /// written to the real disk, Docker or the network, and every action is refused.
    static let isDemo = CommandLine.arguments.contains("--demo") || ProcessInfo.processInfo.environment["BALAI_DEMO"] == "1"

    @Published var section: SidebarItem? = .overview
    @Published var config = AppModel.isDemo ? BalaiConfig.demo : AppModel.loadConfig() {
        didSet {
            guard config != oldValue else { return }
            if !AppModel.isDemo { config.save() }
            recompute()
        }
    }
    @Published var scan: ScanResult?
    @Published var candidates: [Candidate] = []
    @Published var selected = Set<String>()
    @Published var isScanning = false
    @Published var progress = ""
    @Published var caches: [CacheEntry] = []
    @Published var cachesLoaded = false
    @Published var cachesLoading = false
    @Published var stats = SystemSnapshot()
    @Published var tips: [Optimization] = []
    @Published var busy = Set<String>()
    @Published var notice: Notice?
    /// Deleted branches from the action journal that can still be restored, newest first.
    @Published var deletedBranches: [JournalEntry] = []
    /// Git projects whose root carries the Time Machine exclusion.
    @Published var backupExcluded = Set<String>()
    @Published var showBackupSheet = false
    /// Latest automatic tidy run, from the journal.
    @Published var lastAutoRun: JournalEntry?
    @Published var autoTidyRunning = false
    /// Result of "Preview now" in Settings; nil until asked.
    @Published var autoTidyPreview: [Candidate]?
    private var autoTidyLoop: Task<Void, Never>?
    /// Everything cleaned so far (app, `balai` and MCP together), and its steps.
    @Published var tally = Tally()
    /// Selected row of the Projects table.
    @Published var selectedProject: Project.ID?

    init() {
        if let bundled = Bundle.main.url(forAuxiliaryExecutable: "balai")?.path {
            Optimizations.cliPath = bundled
        }
        if AppModel.isDemo {
            scan = DemoData.scan()
            stats = DemoData.stats()
            caches = DemoData.caches(); cachesLoaded = true
            tips = DemoData.tips()
            backupExcluded = []
        } else {
            scan = ScanStore.load()
            stats = SystemStats.snapshot(config: config, includeProcesses: false)
        }
        recompute(selectSafe: true)
        refreshJournal()
        refreshBackupState()
        // Debug: `--section tidy|projects|caches|agents|tips` opens on that screen.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--section"), i + 1 < args.count, let item = SidebarItem(rawValue: args[i + 1]) {
            section = item
        }
        // Debug: `--project <name>` selects that row of the Projects table.
        if let i = args.firstIndex(of: "--project"), i + 1 < args.count {
            selectedProject = scan?.projects.first { $0.name == args[i + 1] }?.id
        }
    }

    /// Carries over an install from when the app was "Range ta chambre": folders, the daily job,
    /// and the preferences stored under the old bundle identifier.
    static func migrateLegacy() {
        if let bundled = Bundle.main.url(forAuxiliaryExecutable: "balai")?.path { Optimizations.cliPath = bundled }
        Legacy.migrate()
        let defaults = UserDefaults.standard
        guard Bundle.main.bundleIdentifier != nil, !defaults.bool(forKey: "migratedFromRangeTaChambre") else { return }
        for (key, value) in defaults.persistentDomain(forName: Legacy.bundleIdentifier) ?? [:] where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: "migratedFromRangeTaChambre")
    }

    /// The configuration is the first thing read, so the old install is carried over just before.
    static func loadConfig() -> BalaiConfig {
        migrateLegacy()
        return BalaiConfig.load()
    }

    // MARK: Time Machine, whole projects

    /// In demo mode, refuses an action with a notice and returns true.
    func refusedInDemo(_ what: String = "This action") -> Bool {
        guard AppModel.isDemo else { return false }
        notice = Notice(title: "Demo mode: \(what) is disabled", details: ["Nothing on this Mac is changed or read in demo mode."])
        return true
    }

    func refreshBackupState() {
        guard !AppModel.isDemo else { return }
        let paths = (scan?.projects ?? []).filter { $0.backup != nil }.map(\.path)
        backupExcluded = Set(paths.filter(Backup.isExcluded))
    }

    /// Excluded projects that gained local-only work since: that work is not backed up.
    var staleExclusions: [Project] {
        (scan?.projects ?? []).filter { p in
            backupExcluded.contains(p.path) && (p.backup.map { $0.level != .recoverable } ?? false)
        }
    }

    func setBackup(_ projects: [Project], excluded: Bool, force: Bool = false) {
        guard !projects.isEmpty, !refusedInDemo("changing Time Machine exclusions") else { return }
        projects.forEach { busy.insert("backup:\($0.path)") }
        Task {
            let results: [(String, String, Bool)] = await background {
                projects.map { p in
                    do {
                        return (p.name, excluded ? try Backup.exclude(p, force: force) : try Backup.include(path: p.path), true)
                    } catch {
                        return (p.name, error.localizedDescription, false)
                    }
                }
            }
            projects.forEach { busy.remove("backup:\($0.path)") }
            refreshBackupState()
            let failures = results.filter { !$0.2 }.map(\.1)
            let done = results.count - failures.count
            notice = Notice(
                title: excluded ? "\(done) project\(done == 1 ? "" : "s") left out of Time Machine"
                                : "\(done) project\(done == 1 ? "" : "s") backed up again",
                details: failures, isError: !failures.isEmpty)
            await refreshTips()
        }
    }

    /// Reloads the running total; returns a line to show when a step was passed since `before`.
    @discardableResult
    func refreshTally(since before: Int64? = nil) -> [String] {
        tally = AppModel.isDemo ? DemoData.tally() : Tally.load()
        return before.flatMap { Milestones.celebration(from: $0, to: tally.totalBytes) }.map { [$0] } ?? []
    }

    func refreshJournal() {
        refreshTally()
        if AppModel.isDemo {
            deletedBranches = DemoData.deletedBranches()
            lastAutoRun = DemoData.lastAutoRun()
            return
        }
        deletedBranches = Array(Journal.restorableBranches().prefix(100))
        lastAutoRun = Journal.runs().first
    }

    // MARK: Automatic tidying

    /// Checks every 15 minutes whether a run is due; does nothing while the mode is off.
    func startAutoTidyLoop() {
        guard autoTidyLoop == nil, !AppModel.isDemo else { return }
        autoTidyLoop = Task { [weak self] in
            while !Task.isCancelled {
                if let self, self.config.autoTidy, !self.autoTidyRunning, !self.isScanning {
                    let interval = Double(max(1, self.config.autoTidyIntervalHours)) * 3600
                    if Date().timeIntervalSince(self.lastAutoRun?.date ?? .distantPast) >= interval {
                        await self.runAutoTidy()
                    }
                }
                try? await Task.sleep(for: .seconds(15 * 60))
            }
        }
    }

    func previewAutoTidy() {
        guard let scan else { autoTidyPreview = []; return }
        autoTidyPreview = AutoTidy.plan(scan: scan, config: config)
    }

    func runAutoTidy() async {
        guard !refusedInDemo("automatic tidying") else { return }
        autoTidyRunning = true
        let before = Tally.load().totalBytes
        let config = self.config
        let (scan, report) = await background { () -> (ScanResult, AutoTidy.Report) in
            let scan = Scanner(config: config).scan()  // fresh verdicts before acting
            return (scan, AutoTidy.run(scan: scan, config: config, dryRun: false))
        }
        self.scan = scan
        for (c, o) in report.outcomes where o.ok { forget(c) }
        if let current = self.scan { ScanStore.save(current) }
        autoTidyRunning = false
        recompute()
        refreshJournal()
        refreshQuickStats()
        let step = refreshTally(since: before)
        let done = report.outcomes.filter { $0.1.ok }.count
        guard done > 0 || report.freedBytes > 0 || !report.failures.isEmpty else { return }
        let title = "Rangé automatiquement : \(formatBytes(report.freedBytes)) freed"
        let body = "\(done) item\(done == 1 ? "" : "s") cleaned" + (report.failures.isEmpty ? "." : ", \(report.failures.count) skipped.")
            + (step.first.map { " " + $0 } ?? "")
        notice = Notice(title: title, details: [body] + report.failures, isError: !report.failures.isEmpty)
        notify(title: title, body: body)
    }

    /// Posts a system notification when allowed; the in-app notice is always shown too.
    func notify(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }  // `swift run` has no bundle
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func requestNotificationPermission() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    func restore(_ entry: JournalEntry) {
        guard !refusedInDemo("restoring a branch") else { return }
        busy.insert("restore:\(entry.id)")
        Task {
            let outcome = await background { Journal.restore(entry) }
            busy.remove("restore:\(entry.id)")
            notice = Notice(title: outcome.ok ? "Branch \(entry.branch ?? "") restored" : "Could not restore \(entry.branch ?? "")",
                            details: outcome.ok ? [outcome.message] : [outcome.message], isError: !outcome.ok)
            refreshJournal()
        }
    }

    /// Finished work and forgotten folders, without the opt-in worktree dependencies.
    var finished: [Candidate] { candidates.filter { $0.confidence != .dependencies } }
    /// The opt-in dependency and build folders of checkouts that stay.
    var dependencyBytes: Int64 { candidates.filter { $0.confidence == .dependencies }.reduce(0) { $0 + $1.sizeBytes } }
    var everything: [Candidate] { Candidates.everything(candidates) }
    var safeBytes: Int64 { candidates.filter { $0.confidence == .safe }.reduce(0) { $0 + $1.sizeBytes } }
    var selectedBytes: Int64 { candidates.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.sizeBytes } }
    var cleanableCacheBytes: Int64 { caches.filter { $0.safety == .safe }.reduce(0) { $0 + $1.sizeBytes } }

    func recompute(selectSafe: Bool = false) {
        candidates = scan.map { Candidates.compute($0, config: config) } ?? []
        let ids = Set(candidates.map(\.id))
        // Only regenerable folders are preselected; worktrees and branches are always opt-in.
        selected = selectSafe
            ? Set(candidates.filter { $0.confidence == .safe && $0.kind == .artifact }.map(\.id))
            : selected.intersection(ids)
    }

    func startIfNeeded() {
        guard !AppModel.isDemo else { return }
        if scan == nil || Date().timeIntervalSince(scan!.date) > 3600 { rescan() }
        Task { await refreshTips() }
        startAutoTidyLoop()
    }

    func rescan() {
        guard !isScanning, !refusedInDemo("scanning") else { return }
        isScanning = true
        progress = "Starting…"
        let config = self.config
        Task {
            let result = await background {
                let scanner = Scanner(config: config)
                scanner.progress = { text in DispatchQueue.main.async { self.progress = text } }
                return scanner.scan()
            }
            scan = result
            isScanning = false
            recompute(selectSafe: true)
            refreshBackupState()
            await refreshTips()
        }
    }

    func refreshCaches() {
        guard !AppModel.isDemo else { caches = DemoData.caches(); cachesLoaded = true; return }
        guard !cachesLoading else { return }
        cachesLoading = true
        Task {
            caches = await background { Caches.scan() }
            cachesLoading = false
            cachesLoaded = true
        }
    }

    /// Cheap disk and memory refresh after a clean. Keeps the agent and process lists
    /// of the last full snapshot instead of blanking them until the next poll.
    func refreshQuickStats() {
        guard !AppModel.isDemo else { return }
        var s = SystemStats.snapshot(config: config, includeProcesses: false)
        s.agents = stats.agents
        s.topProcesses = stats.topProcesses
        if s.agents.count > config.maxAgentSessions {
            s.warnings.append("\(s.agents.count) coding agent sessions are running (limit: \(config.maxAgentSessions)).")
        }
        stats = s
    }

    func refreshStats() async {
        guard !AppModel.isDemo else { stats = DemoData.stats(); return }
        let config = self.config
        stats = await background { SystemStats.snapshot(config: config) }
    }

    func refreshTips() async {
        guard !AppModel.isDemo else { tips = DemoData.tips(); return }
        let scan = self.scan
        tips = await background { Optimizations.all(scan: scan) }
    }

    // MARK: Cleaning

    /// Drops a cleaned item from the in-memory scan so the UI updates without a rescan.
    private func forget(_ c: Candidate) {
        guard var scan, let i = scan.projects.firstIndex(where: { $0.path == c.repoPath }) else { return }
        switch c.kind {
        case .artifact:
            scan.projects[i].artifacts.removeAll { $0.path == c.path }
            for j in scan.projects[i].worktrees.indices {
                let before = scan.projects[i].worktrees[j].artifacts.count
                scan.projects[i].worktrees[j].artifacts.removeAll { $0.path == c.path }
                if scan.projects[i].worktrees[j].artifacts.count < before {
                    scan.projects[i].worktrees[j].sizeBytes = max(0, scan.projects[i].worktrees[j].sizeBytes - c.sizeBytes)
                }
            }
        case .worktree:
            scan.projects[i].worktrees.removeAll { $0.path == c.path }
            if c.deleteBranch { scan.projects[i].branches.removeAll { $0.name == c.branch } }
        case .branch:
            scan.projects[i].branches.removeAll { $0.name == c.branch }
        }
        scan.projects[i].sizeBytes = max(0, scan.projects[i].sizeBytes - c.sizeBytes)
        self.scan = scan
    }

    func clean(_ items: [Candidate]) {
        guard !items.isEmpty, !refusedInDemo("cleaning") else { return }
        busy.formUnion(items.map(\.id))
        Task {
            let before = Tally.load().totalBytes
            var freed: Int64 = 0
            var failures: [String] = []
            let recheck = Recheck()  // the scan may be hours old: each item is checked again just before
            for item in items {
                let outcome = await background { Cleaner.clean(item, recheck: recheck) }
                busy.remove(item.id)
                if outcome.ok {
                    freed += outcome.freedBytes
                    forget(item)
                } else {
                    freed += outcome.freedBytes  // a folder emptied only in part
                    failures.append("\(item.title): \(outcome.message)")
                }
            }
            if let scan { ScanStore.save(scan) }
            recompute()
            refreshJournal()
            let cleaned = items.count - failures.count
            notice = Notice(
                title: failures.isEmpty
                    ? "C'est rangé ! \(formatBytes(freed)) freed."
                    : "\(cleaned) cleaned (\(formatBytes(freed))), \(failures.count) skipped",
                details: refreshTally(since: before) + failures, isError: !failures.isEmpty)
            refreshQuickStats()
        }
    }

    func delete(_ artifact: Artifact, in project: Project) {
        var c = Candidate(
            id: "artifact:\(artifact.path)", kind: .artifact, confidence: .safe, title: Paths.tilde(artifact.path),
            detail: "", projectName: project.name, repoPath: project.path, path: artifact.path, branch: nil,
            sizeBytes: artifact.sizeBytes)
        c.ownerPath = project.path; c.inUse = project.processInside ?? false
        clean([c])
    }

    /// Deletes the regenerable folders inside these worktrees; the worktrees, their
    /// branches and uncommitted work stay. Goes through `Cleaner.deleteArtifact`.
    func deleteDependencies(of worktrees: [Worktree], in project: Project) {
        clean(worktrees.flatMap { w in
            w.artifacts.filter { $0.sizeBytes > 0 }.map { Candidates.dependency($0, in: w, of: project) }
        })
    }

    /// Second step of image removal: exactly the images the user reviewed.
    func removeImages(_ cache: CacheEntry, items: [Caches.ImageRemoval]) {
        guard !refusedInDemo("removing images") else { return }
        busy.insert("cache:\(cache.id)")
        Task {
            let before = Tally.load().totalBytes
            let outcome = await background { Caches.removeImages(items, entryID: cache.id) }
            busy.remove("cache:\(cache.id)")
            notice = Notice(
                title: outcome.ok ? "\(cache.name): \(outcome.message), \(formatBytes(outcome.freedBytes)) freed." : "\(cache.name) was not fully cleaned",
                details: refreshTally(since: before) + (outcome.ok ? [] : [outcome.message]), isError: !outcome.ok)
            cachesLoading = false
            refreshCaches()
            refreshQuickStats()
        }
    }

    func clean(_ cache: CacheEntry) {
        guard !refusedInDemo("cleaning caches") else { return }
        busy.insert("cache:\(cache.id)")
        Task {
            let before = Tally.load().totalBytes
            let outcome = await background { Caches.clean(cache) }
            busy.remove("cache:\(cache.id)")
            notice = Notice(
                title: outcome.ok ? "\(cache.name): \(formatBytes(outcome.freedBytes)) freed." : "\(cache.name) was not cleaned",
                details: refreshTally(since: before) + (outcome.ok ? [] : [outcome.message]), isError: !outcome.ok)
            cachesLoading = false
            refreshCaches()
            refreshQuickStats()
        }
    }

    func apply(_ tip: Optimization, remove: Bool = false) {
        guard !refusedInDemo("changing settings") else { return }
        busy.insert("tip:\(tip.id)")
        let scan = self.scan
        let id = remove ? "\(tip.id):remove" : tip.id
        Task {
            let result: Result<String, Error> = await background {
                Result { try Optimizations.apply(id, scan: scan) }
            }
            busy.remove("tip:\(tip.id)")
            switch result {
            case .success(let message): notice = Notice(title: "Done: \(message)")
            case .failure(let error): notice = Notice(title: "Could not apply", details: [error.localizedDescription], isError: true)
            }
            await refreshTips()
        }
    }
}

func reveal(_ path: String) {
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
}

func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
