import Foundation
import BalaiCore

let usage = """
    balai - Un coup de balai ! Tidy up your development Mac.

    USAGE
      balai scan [--no-gh] [--json]   Find projects, worktrees and regenerable folders
      balai todo [--rescan]           What can be tidied up, with ids
      balai clean [--all] [--deps] [--yes]
                                    Clean the safe candidates (--all: also the ones to review,
                                    --deps: also every other dependency/build folder, in use or not;
                                    --worktree-deps is an alias)
      balai auto [--dry-run] [--force]
                                    Keep obvious things tidy (needs autoTidy: true in the
                                    config, or --force); --dry-run only shows the plan
      balai undo [--list] [<id>] [--yes]
                                    Recreate branches deleted by balai or the app (journal:
                                    ~/Library/Logs/balai/actions.jsonl)
      balai backup [--json]           Which git projects could be cloned back, and their Time Machine state
      balai backup exclude <path>... [--force]
                                    Leave projects out of Time Machine (recoverable ones; --force
                                    for projects with local-only work, never without a remote)
      balai backup include <path>...  Back them up again
      balai caches                    Machine-wide caches (package managers, Docker, agents...)
      balai caches clean <id> [--yes] Clean one cache; Docker images ask twice, after listing them
                                    (or --yes --yes-really)
      balai status [--json]           Disk, memory, load, running coding agents, limits, and how
                                    much was tidied so far
      balai tips [apply <id>]         Optimizations for machines running coding agents
      balai mcp                       Run the MCP server on stdio
      balai config                    Show the configuration file

    Nothing is deleted without confirmation. Worktrees are never force-removed.
    """

Legacy.migrate()  // settings and journal of an install from when this was "Range ta chambre" and `rtc`
var args = Array(CommandLine.arguments.dropFirst())
let command = args.isEmpty ? "help" : args.removeFirst()
func flag(_ name: String) -> Bool { args.contains(name) }
let tty = isatty(STDOUT_FILENO) != 0
func style(_ text: String, _ code: String) -> String { tty ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text }
func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}
func size(_ bytes: Int64) -> String {
    let s = formatBytes(bytes)
    return String(repeating: " ", count: max(0, 9 - s.count)) + s
}
/// The running total, read before a cleanup so a step passed during it can be announced.
let tidiedBefore = Tally.load().totalBytes
func announceStep() {
    let total = Tally.load().totalBytes
    if let line = Milestones.celebration(from: tidiedBefore, to: total) { print(style(line, "1;32")) }
    if total > tidiedBefore { print(style("\(formatBytes(total)) tidied so far.", "2")) }
}
func stderr(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

func encode<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    return String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self)
}

func runScan() -> ScanResult {
    var config = BalaiConfig.load()
    if flag("--no-gh") { config.useGitHub = false }
    let scanner = Scanner(config: config)
    if tty { scanner.progress = { stderr("  \($0)") } }
    return scanner.scan()
}

func storedScan() -> ScanResult {
    if !flag("--rescan"), let scan = ScanStore.load() { return scan }
    return runScan()
}

func verdictLabel(_ v: Verdict) -> String {
    switch v {
    case .done: return style("done", "32")
    case .prunable: return style("gone", "32")
    case .stale: return style("stale", "33")
    case .review: return style("review", "33")
    case .dirty: return style("dirty", "31")
    case .locked: return style("locked", "35")
    case .active: return style("active", "2")
    }
}

func printCandidates(_ candidates: [Candidate]) {
    for group in [Candidate.Confidence.safe, .review, .dependencies] {
        let items = candidates.filter { $0.confidence == group }
        guard !items.isEmpty else { continue }
        let total = items.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let title = group == .safe ? "Safe to clean" : group == .review ? "Worth a look"
            : "Dependencies and build folders (opt-in: balai clean --deps)"
        print(style("\n\(title) (\(formatBytes(total)))", "1"))
        for c in items {
            let what = c.kind == .artifact ? c.title : "\(c.projectName) \(c.kind.rawValue) \(c.title)"
            print("  \(size(c.sizeBytes))  \(what)  \(style(c.detail, "2"))\(c.inUse ? style("  in use", "33") : "")")
        }
    }
}

switch command {
case "scan":
    let scan = runScan()
    if flag("--json") { print(encode(scan)); break }
    print(style("\(scan.projects.count) projects, \(formatBytes(scan.totalArtifactBytes)) regenerable, scanned in \(String(format: "%.1f", scan.duration)) s\n", "1"))
    print(style("\(pad("PROJECT", 28)) \(pad("TOTAL", 9)) \(pad("REGEN.", 9))  \(pad("LAST ACTIVITY", 15)) BRANCH", "2"))
    for p in scan.projects {
        let dirty = p.dirtyFiles > 0 ? style(" *\(p.dirtyFiles)", "31") : ""
        print("\(pad(String(p.name.prefix(27)), 28)) \(size(p.sizeBytes)) \(size(p.artifactBytes))  \(pad(relativeAge(p.lastActivity), 15)) \(p.currentBranch ?? (p.isGit ? "(detached)" : "-"))\(dirty)")
        for w in p.worktrees {
            print("  └ \(pad(String((w.branch ?? w.name).prefix(40)), 41)) \(size(w.sizeBytes))  \(verdictLabel(w.verdict)) \(style(w.reason, "2"))")
        }
    }
    let candidates = Candidates.compute(scan, config: BalaiConfig.load())
    let finished = candidates.filter { $0.confidence != .dependencies }
    let deps = candidates.filter { $0.confidence == .dependencies }
    print("\n\(finished.count) things to tidy up (\(formatBytes(finished.reduce(0) { $0 + $1.sizeBytes })))"
          + ", plus \(formatBytes(deps.reduce(0) { $0 + $1.sizeBytes })) of other dependency and build folders. See `balai todo`.")

case "todo":
    let scan = storedScan()
    let candidates = Candidates.compute(scan, config: BalaiConfig.load())
    if flag("--json") { print(encode(candidates)); break }
    if candidates.isEmpty { print("C'est propre. Nothing to tidy up."); break }
    printCandidates(candidates)
    print(style("\nScanned \(relativeAge(scan.date)). Run `balai clean` to clean the safe ones.", "2"))

case "clean":
    let scan = runScan()  // always act on fresh verdicts
    var candidates = Candidates.compute(scan, config: BalaiConfig.load())
    var groups: Set<Candidate.Confidence> = [.safe]
    if flag("--all") { groups.insert(.review) }
    if flag("--deps") || flag("--worktree-deps") { groups.insert(.dependencies) }
    candidates = candidates.filter { groups.contains($0.confidence) }
    if candidates.isEmpty { print("C'est propre. Nothing to clean."); break }
    printCandidates(candidates)
    if !flag("--yes") {
        print("\nClean these \(candidates.count) items? [y/N] ", terminator: "")
        guard let answer = readLine(), ["y", "yes", "o", "oui"].contains(answer.lowercased()) else {
            print("Nothing was touched."); break
        }
    }
    var freed: Int64 = 0
    let recheck = Recheck()
    for c in candidates {
        let outcome = Cleaner.clean(c, recheck: recheck)
        freed += outcome.freedBytes
        print("  \(outcome.ok ? style("ok", "32") : style("skipped", "31"))  \(c.title): \(outcome.message)")
    }
    print(style("\nFreed \(formatBytes(freed)).", "1"))
    announceStep()

case "auto":
    let config = BalaiConfig.load()
    let dryRun = flag("--dry-run")
    if !config.autoTidy && !dryRun && !flag("--force") {
        print("Automatic tidying is off (autoTidy in \(Paths.tilde(BalaiConfig.url.path))). Nothing done.")
        break
    }
    var scanConfig = config
    if flag("--no-gh") { scanConfig.useGitHub = false }
    let scanner = Scanner(config: scanConfig)
    if tty { scanner.progress = { stderr("  \($0)") } }
    let scan = scanner.scan()  // always on fresh verdicts
    let report = AutoTidy.run(scan: scan, config: config, dryRun: dryRun)
    let stamp = ISO8601DateFormatter().string(from: Date())
    print(style("\(stamp)  \(dryRun ? "Automatic tidy plan (dry run, nothing touched)" : "Automatic tidy")", "1"))
    if report.planned.isEmpty { print("  Nothing obvious to tidy.") }
    if dryRun {
        for c in report.planned {
            let what = c.kind == .artifact ? c.title : "\(c.projectName) \(c.kind.rawValue) \(c.title)"
            print("  \(size(c.sizeBytes))  \(what)  \(style(c.detail, "2"))\(c.deleteBranch ? style("  + branch", "33") : "")")
        }
    } else {
        for (c, o) in report.outcomes {
            print("  \(o.ok ? style("ok", "32") : style("skipped", "31"))  \(size(c.sizeBytes))  \(c.title): \(o.message)")
        }
    }
    for d in report.docker {
        print("  \(dryRun ? "would run" : d.ok ? style("ok", "32") : style("failed", "31"))  \(d.command)\(d.freed > 0 ? " (\(formatBytes(d.freed)))" : "")")
    }
    let total = report.planned.reduce(Int64(0)) { $0 + $1.sizeBytes }
    print(dryRun ? "\nWould free about \(formatBytes(total)) (plus Docker)." : "\nFreed \(formatBytes(report.freedBytes)). Undo branches with `balai undo`.")
    if !dryRun { announceStep() }

case "undo":
    let restorable = Journal.restorableBranches()
    if flag("--list") {
        let all = Journal.entries()
        if all.isEmpty { print("The journal is empty (\(Journal.path))."); break }
        for e in all.prefix(50) {
            let when = ISO8601DateFormatter().string(from: e.date)
            let what = e.kind == .worktree ? (e.worktreePath.map(Paths.tilde) ?? "") : (e.branch ?? "")
            let undo = restorable.contains { $0.id == e.id } ? style("  restorable", "32") : ""
            print("  \(e.id.prefix(8))  \(when)  \(pad(e.kind.rawValue, 8)) \(pad((e.repo as NSString).lastPathComponent, 20)) \(what)  \(e.tip.map { String($0.prefix(10)) } ?? "-")  \(style(e.result, "2"))\(undo)")
        }
        break
    }
    let ids = args.filter { !$0.hasPrefix("--") }
    let targets = ids.isEmpty ? restorable : restorable.filter { e in ids.contains { e.id.hasPrefix($0) } }
    if targets.isEmpty { print("Nothing to restore. See `balai undo --list`."); break }
    for e in targets { print("  \(pad((e.repo as NSString).lastPathComponent, 20)) \(e.branch ?? "")  at \(e.tip?.prefix(10) ?? "")") }
    if !flag("--yes") {
        print("\nRecreate these \(targets.count) branches? [y/N] ", terminator: "")
        guard let answer = readLine(), ["y", "yes", "o", "oui"].contains(answer.lowercased()) else {
            print("Nothing was touched."); break
        }
    }
    for e in targets {
        let r = Journal.restore(e)
        print("  \(r.ok ? style("ok", "32") : style("skipped", "31"))  \(e.branch ?? ""): \(r.message)")
    }

case "backup":
    let sub = args.first(where: { !$0.hasPrefix("--") })
    let paths = args.filter { !$0.hasPrefix("--") }.dropFirst().map {
        URL(fileURLWithPath: Paths.expand($0)).standardizedFileURL.path
    }
    switch sub {
    case "exclude":
        if paths.isEmpty { stderr("usage: balai backup exclude <path>... [--force]"); exit(2) }
        var failed = false
        for path in paths {
            guard let p = Backup.assess(path: path) else { print("  \(style("skipped", "31"))  \(path): not a git project root"); failed = true; continue }
            do { print("  \(style("ok", "32"))  " + (try Backup.exclude(p, force: flag("--force")))) }
            catch { print("  \(style("refused", "31"))  \(error.localizedDescription)"); failed = true }
        }
        if failed { exit(1) }
    case "include":
        if paths.isEmpty { stderr("usage: balai backup include <path>..."); exit(2) }
        for path in paths {
            do { print("  \(style("ok", "32"))  " + (try Backup.include(path: path))) }
            catch { print("  \(style("failed", "31"))  \(error.localizedDescription)") }
        }
    default:
        let scan = storedScan()
        let git = scan.projects.filter { $0.isGit && $0.backup != nil }
        if flag("--json") {
            struct Row: Encodable {
                var path: String; var level: String; var reasons: [String]; var excluded: Bool
                var sizeBytes: Int64; var savedBytes: Int64
            }
            print(encode(git.map {
                Row(path: $0.path, level: $0.backup!.level.rawValue, reasons: $0.backup!.reasons,
                    excluded: Backup.isExcluded($0.path), sizeBytes: $0.sizeBytes, savedBytes: Backup.savedBytes($0))
            }))
            break
        }
        for level in [BackupSafety.Level.recoverable, .partly, .localOnly] {
            let items = git.filter { $0.backup?.level == level }
            guard !items.isEmpty else { continue }
            let title = level == .recoverable ? "Recoverable from the remote" : level == .partly ? "Has local-only work" : "No remote (never excluded)"
            print(style("\n\(title) (\(items.count))", "1"))
            for p in items {
                let state = Backup.isExcluded(p.path) ? style("excluded", "33") : "backed up"
                let reasons = p.backup!.reasons.joined(separator: "; ")
                print("  \(size(Backup.savedBytes(p)))  \(pad(p.name, 28)) \(pad(state, 10)) \(style(reasons, "2"))")
            }
        }
        let stale = Backup.staleExclusions(scan)
        if !stale.isEmpty {
            print(style("\nExcluded from backup but with local-only work:", "31"))
            for p in stale { print("  \(p.name): \(p.backup!.reasons.joined(separator: "; ")). Fix: balai backup include \(Paths.tilde(p.path))") }
        }
        print(style("\nScanned \(relativeAge(scan.date)). Exclude with `balai backup exclude <path>`.", "2"))
    }

case "caches":
    func ask(_ question: String) -> Bool {
        print(question + " [y/N] ", terminator: "")
        return readLine().map { ["y", "yes", "o", "oui"].contains($0.lowercased()) } ?? false
    }
    if args.first == "clean" {
        guard let id = args.dropFirst().first(where: { !$0.hasPrefix("--") }) else {
            stderr("usage: balai caches clean <id> [--yes] [--yes-really]   (ids: balai caches --json)"); exit(2)
        }
        guard let entry = Caches.scan().first(where: { $0.id == id }) else { stderr("unknown or empty cache: \(id)"); exit(1) }
        guard entry.canClean else { print("\(entry.name) is informational: \(entry.detail)"); break }
        if Caches.imageEntryIDs.contains(id) {
            // Two confirmations, the second one after the exact list.
            guard let items = Caches.imagesToRemove(id) else { print("Docker could not be queried; nothing removed."); exit(1) }
            if items.isEmpty { print("No image to remove."); break }
            print(style("\(entry.name): \(entry.detail)", "1"))
            if !flag("--yes"), !ask("Continue to the list of images?") { print("Nothing was touched."); break }
            for item in items { print("  \(size(item.sizeBytes))  \(pad(relativeAge(item.created), 14)) \(item.name)") }
            print("\(items.count) images, frees at least \(formatBytes(items.reduce(0) { $0 + $1.uniqueBytes })).")
            if id == "docker-images" { print(style("These are current, usable images: they will have to be pulled or rebuilt.", "33")) }
            if !(flag("--yes") && flag("--yes-really")), !ask("Really remove these \(items.count) images?") {
                print("Nothing was touched."); break
            }
            let outcome = Caches.removeImages(items, entryID: id)
            print("  \(outcome.ok ? style("ok", "32") : style("partly", "31"))  \(outcome.message), \(formatBytes(outcome.freedBytes)) freed")
            announceStep()
            break
        }
        print("\(entry.name): \(entry.detail)")
        if !flag("--yes"), !ask("Clean it (\(entry.commandLine ?? "empties the folder"))?") { print("Nothing was touched."); break }
        let outcome = Caches.clean(entry)
        print("  \(outcome.ok ? style("ok", "32") : style("failed", "31"))  \(outcome.message), \(formatBytes(outcome.freedBytes)) freed")
        announceStep()
        break
    }
    let caches = Caches.scan()
    if flag("--json") { print(encode(caches)); break }
    var category = ""
    for c in caches.sorted(by: { ($0.category, -$0.sizeBytes) < ($1.category, -$1.sizeBytes) }) {
        if c.category != category { category = c.category; print(style("\n\(category)", "1")) }
        let note = c.safety == .info ? style(" (info)", "2") : c.safety == .careful ? style(" (careful)", "33") : ""
        print("  \(size(c.sizeBytes))  \(pad(c.name, 34))\(note)")
    }
    print(style("\nTotal: \(formatBytes(caches.reduce(0) { $0 + $1.sizeBytes })). Clean them from the app or via the MCP `clean` tool.", "2"))

case "status":
    let s = SystemStats.snapshot()
    if flag("--json") { print(encode(s)); break }
    print("Disk     \(formatBytes(s.diskFree)) free of \(formatBytes(s.diskTotal))")
    print("Memory   \(formatBytes(s.memUsed)) used of \(formatBytes(s.memTotal)), pressure \(s.memoryPressure), swap \(formatBytes(s.swapUsed))")
    print("CPU      load \(String(format: "%.2f", s.load1)) on \(s.cores) cores")
    if !s.agents.isEmpty { print(style("\nCoding agents", "1")) }
    for a in s.agents {
        print("  \(pad(a.agent, 12)) \(size(a.rssBytes))  \(String(format: "%5.1f%% CPU", a.cpu))  \(a.processCount) procs  \(a.cwd.map(Paths.tilde) ?? "")\(a.launcher.map { "  (via \($0))" } ?? "")")
    }
    let tally = Tally.load()
    if tally.totalBytes > 0 {
        print("\nTidied   \(formatBytes(tally.totalBytes)) so far"
              + (Milestones.next(tally.totalBytes).map { ", next step \(Milestones.label($0))" } ?? ""))
    }
    for w in s.warnings { print(style("! \(w)", "33")) }
    if s.ok { print(style("\nAll within limits.", "32")) }

case "tips":
    let scan = ScanStore.load()
    if args.first == "apply", args.count > 1 {
        do { print(try Optimizations.apply(args[1], scan: scan)) } catch {
            stderr("error: \(error.localizedDescription)"); exit(1)
        }
        break
    }
    for o in Optimizations.all(scan: scan) {
        let mark: String
        switch o.state {
        case .applied: mark = style("[x]", "32")
        case .available: mark = "[ ]"
        case .unavailable: mark = style("[-]", "2")
        case .info: mark = style("[i]", "36")
        }
        print("\(mark) \(style(o.title, "1")) \(style("(\(o.id))", "2"))")
        print("    \(o.summary)\(o.note.isEmpty ? "" : " " + style("[\(o.note)]", "2"))")
    }
    print(style("\nApply one with `balai tips apply <id>`.", "2"))

case "mcp":
    MCPServer().run()

case "config":
    let config = BalaiConfig.load()
    if !FileManager.default.fileExists(atPath: BalaiConfig.url.path) { config.save() }
    print(BalaiConfig.url.path)
    print(encode(config))

case "help", "--help", "-h":
    print(usage)

default:
    stderr("unknown command: \(command)\n\n\(usage)")
    exit(2)
}
