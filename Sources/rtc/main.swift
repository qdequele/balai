import Foundation
import RTCCore

let usage = """
    rtc - Range ta chambre ! Tidy up your development Mac.

    USAGE
      rtc scan [--no-gh] [--json]   Find projects, worktrees and regenerable folders
      rtc todo [--rescan]           What can be tidied up, with ids
      rtc clean [--all] [--worktree-deps] [--yes]
                                    Clean the safe candidates (--all: also the ones to review,
                                    --worktree-deps: also dependency/build folders of kept worktrees)
      rtc auto [--dry-run] [--force]
                                    Keep obvious things tidy (needs autoTidy: true in the
                                    config, or --force); --dry-run only shows the plan
      rtc undo [--list] [<id>] [--yes]
                                    Recreate branches deleted by rtc or the app (journal:
                                    ~/Library/Logs/range-ta-chambre/actions.jsonl)
      rtc caches                    Machine-wide caches (package managers, Docker, agents...)
      rtc status [--json]           Disk, memory, load, running coding agents, limits
      rtc tips [apply <id>]         Optimizations for machines running coding agents
      rtc mcp                       Run the MCP server on stdio
      rtc config                    Show the configuration file

    Nothing is deleted without confirmation. Worktrees are never force-removed.
    """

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
func stderr(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

func encode<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    return String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self)
}

func runScan() -> ScanResult {
    var config = RTCConfig.load()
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
            : "Worktree dependencies (opt-in: rtc clean --worktree-deps)"
        print(style("\n\(title) (\(formatBytes(total)))", "1"))
        for c in items {
            let what = c.kind == .artifact ? c.title : "\(c.projectName) \(c.kind.rawValue) \(c.title)"
            print("  \(size(c.sizeBytes))  \(what)  \(style(c.detail, "2"))")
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
    let candidates = Candidates.compute(scan, config: RTCConfig.load())
    let finished = candidates.filter { $0.confidence != .dependencies }
    let deps = candidates.filter { $0.confidence == .dependencies }
    print("\n\(finished.count) things to tidy up (\(formatBytes(finished.reduce(0) { $0 + $1.sizeBytes })))"
          + ", plus \(formatBytes(deps.reduce(0) { $0 + $1.sizeBytes })) of worktree dependencies. See `rtc todo`.")

case "todo":
    let scan = storedScan()
    let candidates = Candidates.compute(scan, config: RTCConfig.load())
    if flag("--json") { print(encode(candidates)); break }
    if candidates.isEmpty { print("C'est propre. Nothing to tidy up."); break }
    printCandidates(candidates)
    print(style("\nScanned \(relativeAge(scan.date)). Run `rtc clean` to clean the safe ones.", "2"))

case "clean":
    let scan = runScan()  // always act on fresh verdicts
    var candidates = Candidates.compute(scan, config: RTCConfig.load())
    var groups: Set<Candidate.Confidence> = [.safe]
    if flag("--all") { groups.insert(.review) }
    if flag("--worktree-deps") { groups.insert(.dependencies) }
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
    for c in candidates {
        let outcome = Cleaner.clean(c)
        freed += outcome.freedBytes
        print("  \(outcome.ok ? style("ok", "32") : style("skipped", "31"))  \(c.title): \(outcome.message)")
    }
    print(style("\nFreed \(formatBytes(freed)).", "1"))

case "auto":
    let config = RTCConfig.load()
    let dryRun = flag("--dry-run")
    if !config.autoTidy && !dryRun && !flag("--force") {
        print("Automatic tidying is off (autoTidy in \(Paths.tilde(RTCConfig.url.path))). Nothing done.")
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
    print(dryRun ? "\nWould free about \(formatBytes(total)) (plus Docker)." : "\nFreed \(formatBytes(report.freedBytes)). Undo branches with `rtc undo`.")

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
    if targets.isEmpty { print("Nothing to restore. See `rtc undo --list`."); break }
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

case "caches":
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
    print(style("\nApply one with `rtc tips apply <id>`.", "2"))

case "mcp":
    MCPServer().run()

case "config":
    let config = RTCConfig.load()
    if !FileManager.default.fileExists(atPath: RTCConfig.url.path) { config.save() }
    print(RTCConfig.url.path)
    print(encode(config))

case "help", "--help", "-h":
    print(usage)

default:
    stderr("unknown command: \(command)\n\n\(usage)")
    exit(2)
}
