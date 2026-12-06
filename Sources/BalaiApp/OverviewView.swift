import BalaiCore
import SwiftUI

struct OverviewView: View {
    @EnvironmentObject var model: AppModel
    @LocalState private var confirmingEverything = false

    /// Four cards across the readable column; the 900 pt minimum window still fits them.
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                hero
                ForEach(model.stats.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                }
                LazyVGrid(columns: columns, spacing: 12) {
                    diskCard
                    memoryCard
                    cpuCard
                    agentsCard
                }
                tidiedCard
                if let scan = model.scan, !scan.projects.isEmpty {
                    breakdown(scan)
                    biggest(scan)
                }
            }
            .padding(20)
        }
        .readableWidth()
        .task {
            model.refreshTally()  // a scheduled `balai auto` or an agent may have cleaned meanwhile
            while !Task.isCancelled {
                await model.refreshStats()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// What the hero announces: finished work first, then the opt-in folders that can be rebuilt.
    private var heroParts: [String] {
        func counted(_ n: Int, _ one: String, _ many: String) -> String? { n == 0 ? nil : "\(n) \(n == 1 ? one : many)" }
        let finished = model.finished
        let branches = finished.filter { $0.kind == .branch }.count
        let worktrees = finished.filter { $0.kind == .worktree }.count
        let folders = finished.filter { $0.kind == .artifact }.count
        var parts = [
            counted(worktrees, "finished worktree", "finished worktrees"),
            counted(branches, "merged branch", "merged branches"),
            counted(folders, "forgotten build folder", "forgotten build folders"),
        ].compactMap { $0 }
        if model.dependencyBytes > 0 {
            parts.append("\(formatBytes(model.dependencyBytes)) of dependencies and build folders that can be rebuilt")
        }
        return parts
    }

    private var hero: some View {
        let reclaimable = model.finished.reduce(Int64(0)) { $0 + $1.sizeBytes } + model.dependencyBytes
        let nothing = model.finished.isEmpty && model.dependencyBytes == 0
        return Card {
            HStack(spacing: 16) {
                Image(systemName: nothing ? "bed.double.fill" : "bed.double")
                    .font(.system(size: 34))
                    .foregroundStyle(.tint)
                    .frame(width: 52)
                VStack(alignment: .leading, spacing: 4) {
                    if model.scan == nil {
                        Text("Let's have a look under the bed").font(.title2.weight(.semibold))
                        Text(model.isScanning ? model.progress : "No scan yet.").foregroundStyle(.secondary)
                    } else if nothing {
                        Text("C'est propre.").font(.title2.weight(.semibold))
                        Text("No finished worktree, no forgotten build folder. Go play outside.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(reclaimable > 0
                             ? "Up to \(formatBytes(reclaimable)) can be freed"
                             : "\(model.finished.count) \(model.finished.count == 1 ? "thing" : "things") to tidy up")
                            .font(.title2.weight(.semibold))
                        Text(heroParts.joined(separator: " · ")).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if model.scan != nil, !nothing {
                    if !model.busy.isEmpty { ProgressView().controlSize(.small) }
                    Button("Show me") { model.section = .tidy }
                        .controlSize(.large)
                    if !model.everything.isEmpty {
                        Button(everythingBytes > 0 ? "Clean everything · \(formatBytes(everythingBytes))" : "Clean everything") {
                            confirmingEverything = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.extraLarge)
                        .monospacedDigit()
                        .disabled(!model.busy.isEmpty || model.isScanning)
                        .help("Everything safe, plus the dependency and build folders nothing is using. You confirm first.")
                    }
                }
            }
        }
        .confirmationDialog(
            "Clean \(model.everything.count) item\(model.everything.count == 1 ? "" : "s") (\(formatBytes(everythingBytes)))?",
            isPresented: $confirmingEverything
        ) {
            Button("Coup de balai !", role: .destructive) { model.clean(model.everything) }
        } message: {
            Text(everythingMessage)
        }
    }

    private var everythingBytes: Int64 { model.everything.reduce(0) { $0 + $1.sizeBytes } }

    /// What the one-click clean does, and what it leaves alone.
    private var everythingMessage: String {
        func counted(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
        let items = model.everything
        let folders = items.filter { $0.kind == .artifact }.count
        let worktrees = items.filter { $0.kind == .worktree }.count
        let branches = items.filter { $0.kind == .branch }.count + items.filter { $0.kind == .worktree && $0.deleteBranch }.count
        let activeToday = items.filter { c in
            c.confidence == .dependencies && (c.ownerActivity.map { Date().timeIntervalSince($0) < 86400 } ?? false)
        }.count
        let inUse = model.candidates.filter { $0.confidence == .dependencies && $0.inUse }.count
        let review = model.candidates.filter { $0.confidence == .review }.count
        var lines: [String] = []
        if folders > 0 {
            lines.append("\(counted(folders, "build or dependency folder", "build or dependency folders")) deleted for good (regenerable)"
                + (activeToday > 0 ? ", \(activeToday) of them in checkouts worked in today: reinstall or rebuild before working there again." : "."))
        }
        if worktrees > 0 { lines.append("\(counted(worktrees, "finished worktree", "finished worktrees")) removed without --force: git refuses if anything is uncommitted.") }
        if branches > 0 { lines.append("\(counted(branches, "merged local branch", "merged local branches")) deleted: restorable from Recently deleted.") }
        var kept: [String] = []
        if inUse > 0 { kept.append(counted(inUse, "folder in use", "folders in use")) }
        if review > 0 { kept.append(counted(review, "worktree worth a look", "worktrees worth a look")) }
        if !kept.isEmpty { lines.append("Left alone: \(kept.joined(separator: ", ")).") }
        return lines.joined(separator: "\n")
    }

    private func metric(_ title: String, icon: String, value: String, detail: String,
                        meter: Double? = nil, tint: Color = .accentColor) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: icon).font(.subheadline).foregroundStyle(.secondary)
                Text(value).font(.title2.weight(.semibold)).monospacedDigit()
                // A meter-sized placeholder and two reserved detail lines keep a grid row's cards the same height.
                if let meter { Meter(value: meter, tint: tint) } else { Color.clear.frame(height: 6) }
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
            }
        }
    }

    private var diskCard: some View {
        let s = model.stats
        let used = s.diskTotal > 0 ? 1 - Double(s.diskFree) / Double(s.diskTotal) : 0
        let freeGB = Double(s.diskFree) / 1e9
        let low = freeGB < Double(model.config.minFreeDiskGB)
        // Getting close: under twice the limit, or under a tenth of the disk.
        let tight = freeGB < Double(model.config.minFreeDiskGB) * 2 || used > 0.9
        return metric("Disk", icon: "internaldrive", value: "\(formatBytes(s.diskFree)) free",
                      detail: "of \(formatBytes(s.diskTotal)) · \(Int((used * 100).rounded()))% used",
                      meter: used, tint: low ? .red : tight ? .orange : .accentColor)
    }

    private var memoryCard: some View {
        let s = model.stats
        let ratio = s.memTotal > 0 ? Double(s.memUsed) / Double(s.memTotal) : 0
        let tint: Color = s.memoryPressure == "normal" ? .accentColor : s.memoryPressure == "warning" ? .orange : .red
        return metric("Memory", icon: "memorychip", value: "\(formatBytes(s.memUsed)) used",
                      detail: "of \(formatBytes(s.memTotal)) · pressure \(s.memoryPressure) · swap \(formatBytes(s.swapUsed))",
                      meter: ratio, tint: tint)
    }

    private var cpuCard: some View {
        let s = model.stats
        let ratio = s.loadPerCore
        return metric("CPU load", icon: "speedometer", value: "\(Int((ratio * 100).rounded()))% of \(s.cores) cores",
                      detail: "load \(formatNumber(s.load1)) · 5 min average \(formatNumber(s.load5))",
                      meter: min(ratio, 1), tint: ratio > model.config.maxLoadPerCore ? .red : .accentColor)
    }

    private var agentsCard: some View {
        let agents = model.stats.agents
        let memory = agents.reduce(Int64(0)) { $0 + $1.rssBytes }
        return metric("Coding agents", icon: "cpu",
                      value: agents.isEmpty ? "None running" : "\(agents.count) session\(agents.count == 1 ? "" : "s")",
                      detail: agents.isEmpty ? "Quiet in here." : "\(formatBytes(memory)) of memory with their child processes")
            .onTapGesture { model.section = .agents }
    }

    /// Everything cleaned so far and the steps on the way: 1 GB, 10 GB, 100 GB, 1 TB...
    private var tidiedCard: some View {
        let total = model.tally.totalBytes
        let next = Milestones.next(total)
        let reached = Milestones.steps.filter { $0 <= total }.count
        // The steps reached, the next one and a glimpse of what follows; never fewer than four.
        let shown = Array(Milestones.steps.prefix(max(4, reached + 2)).suffix(6))
        let since = model.tally.since.formatted(date: .abbreviated, time: .omitted)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Label("Tidied so far", systemImage: "trophy").font(.headline)
                    Spacer()
                    Text(total > 0 ? "\(model.tally.cleanups) cleanup\(model.tally.cleanups == 1 ? "" : "s") since \(since)" : "Nothing yet")
                        .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(formatBytes(total)).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                    if let next {
                        Text("\(formatBytes(next - total)) to go before \(Milestones.label(next))").foregroundStyle(.secondary)
                    } else {
                        Text("Every step reached. Chapeau.").foregroundStyle(.secondary)
                    }
                }
                Meter(value: Milestones.progress(total), tint: .green)
                HStack(spacing: 8) {
                    ForEach(shown, id: \.self) { step in
                        let done = step <= total
                        Label(Milestones.label(step), systemImage: done ? "checkmark.seal.fill" : step == next ? "flag" : "circle.dotted")
                            .font(.caption.weight(done || step == next ? .semibold : .regular))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .foregroundStyle(done ? Color.green : step == next ? Color.primary : Color.secondary)
                            .background(done ? Color.green.opacity(0.14) : Color.secondary.opacity(0.1), in: Capsule())
                    }
                    Spacer()
                }
            }
        }
    }

    private func breakdown(_ scan: ScanResult) -> some View {
        // By what can be done about it: regenerable folders wherever they live, then what is left of the worktrees.
        let regenerable = scan.totalArtifactBytes
        let worktrees = scan.projects.reduce(Int64(0)) { $0 + max(0, $1.worktreeBytes - $1.worktrees.reduce(0) { $0 + $1.artifactBytes }) }
        let total = scan.projects.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let rows: [(String, Int64, Color)] = [
            ("Regenerable: dependencies and build output", regenerable, .blue),
            ("Worktree checkouts", worktrees, .purple),
            ("Sources, history and the rest", max(0, total - regenerable - worktrees), .gray),
        ]
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("What your projects weigh", trailing: formatBytes(total) + (model.isScanning ? " at the last scan · updating…" : ""))
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(rows, id: \.0) { row in
                            RoundedRectangle(cornerRadius: 3).fill(row.2)
                                // The two gaps come out of the width, so the bar ends where the card's text does.
                                .frame(width: max(2, (geo.size.width - 8) * Double(row.1) / Double(max(total, 1))))
                        }
                    }
                }
                .frame(height: 10)
                HStack(spacing: 18) {
                    ForEach(rows, id: \.0) { row in
                        HStack(spacing: 6) {
                            Circle().fill(row.2).frame(width: 8, height: 8)
                            Text(row.0).foregroundStyle(.secondary).lineLimit(1)
                            Text(formatBytes(row.1)).monospacedDigit().fixedSize()
                        }
                        .font(.caption)
                    }
                }
                if model.cachesLoaded {
                    Text("Plus \(formatBytes(model.caches.reduce(0) { $0 + $1.sizeBytes })) in machine-wide caches.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func biggest(_ scan: ScanResult) -> some View {
        let top = Array(scan.projects.sorted { $0.sizeBytes > $1.sizeBytes }.prefix(6))
        let maxSize = Double(max(top.first?.sizeBytes ?? 1, 1))
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Heaviest projects")
                ForEach(top) { p in
                    Button {
                        model.selectedProject = p.id
                        model.section = .projects
                    } label: {
                        HStack(spacing: 12) {
                            Text(p.name).lineLimit(1).frame(width: 170, alignment: .leading)
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.quaternary)
                                    Capsule().fill(Color.secondary.opacity(0.55))
                                        .frame(width: max(4, geo.size.width * Double(p.sizeBytes) / maxSize))
                                    Capsule().fill(.blue)
                                        .frame(width: max(0, geo.size.width * Double(p.artifactBytes) / maxSize))
                                }
                            }
                            .frame(height: 6)
                            Text(formatBytes(p.sizeBytes)).monospacedDigit().frame(width: 80, alignment: .trailing)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .font(.callout)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open \(p.name) in Projects")
                }
                Text("Blue is regenerable: dependencies, build output, caches. Grey is everything else.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
