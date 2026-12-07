import BalaiCore
import SwiftUI

struct OverviewView: View {
    @EnvironmentObject var model: AppModel
    @LocalState private var confirmingEverything = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                PageTitle("Overview", subtitle: subtitle) {
                    HStack(spacing: 8) {
                        Button { model.rescan() } label: {
                            Label(model.isScanning ? "Scanning…" : "Rescan", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.pill)
                        .disabled(model.isScanning)
                        .help("Scan projects, worktrees and build folders again")
                        if model.scan != nil, !model.candidates.isEmpty {
                            Button { model.section = .tidy } label: { Label("Show me", systemImage: "sparkles") }
                                .buttonStyle(.pill)
                        }
                    }
                }
                ForEach(model.stats.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: Style.cardRadius, style: .continuous))
                }
                VStack(spacing: 16) {
                    hero
                    tidiedCard
                }
                VStack(alignment: .leading, spacing: 6) {
                    GroupHeading("This Mac")
                    diskRow
                    memoryRow
                    cpuRow
                    agentsRow
                }
                if let scan = model.scan, !scan.projects.isEmpty {
                    biggest(scan)
                    breakdown(scan)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 32)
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

    private var subtitle: String {
        guard let scan = model.scan else { return model.isScanning ? model.progress : "Nothing scanned yet." }
        return "\(scan.projects.count) projects, scanned \(relativeAge(scan.date))."
    }

    private var reclaimable: Int64 { model.finished.reduce(Int64(0)) { $0 + $1.sizeBytes } + model.dependencyBytes }

    /// One line per kind of thing that can go, with the colour of its bar, a title and what it means.
    private var heroRows: [(color: Color, title: String, detail: String)] {
        func counted(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
        func bytes(_ items: [Candidate]) -> Int64 { items.reduce(0) { $0 + $1.sizeBytes } }
        let finished = model.finished
        let worktrees = finished.filter { $0.kind == .worktree && $0.confidence == .safe }
        let review = finished.filter { $0.kind == .worktree && $0.confidence == .review }
        let branches = finished.filter { $0.kind == .branch }
        let folders = finished.filter { $0.kind == .artifact }
        var rows: [(Color, String, String)] = []
        if !worktrees.isEmpty {
            rows.append((.green, counted(worktrees.count, "finished worktree", "finished worktrees"),
                         "Merged, remote branch gone · \(formatBytes(bytes(worktrees)))"))
        }
        if !branches.isEmpty {
            rows.append((.green, counted(branches.count, "merged branch", "merged branches"), "Restorable after deletion"))
        }
        if !folders.isEmpty {
            rows.append((.blue, counted(folders.count, "forgotten build folder", "forgotten build folders"),
                         "Projects untouched for \(model.config.staleDays) days · \(formatBytes(bytes(folders)))"))
        }
        if !review.isEmpty {
            rows.append((.orange, counted(review.count, "worktree worth a look", "worktrees worth a look"),
                         "Only the folder goes; the branch stays · \(formatBytes(bytes(review)))"))
        }
        if model.dependencyBytes > 0 {
            rows.append((.purple, "\(formatBytes(model.dependencyBytes)) of dependencies and build output",
                         "In projects you still use; rebuilt on demand"))
        }
        return rows
    }

    private var hero: some View {
        let nothing = model.finished.isEmpty && model.dependencyBytes == 0
        // "4,2 GB" set as a big number over its unit, like a date.
        let parts = formatBytes(reclaimable).split(separator: " ", maxSplits: 1).map(String.init)
        return Card(padding: 24) {
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 2) {
                    if model.scan == nil || nothing {
                        Image(systemName: nothing && model.scan != nil ? "bed.double.fill" : "bed.double")
                            .font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(parts.first ?? "").font(Style.title(46)).monospacedDigit()
                            Text(parts.count > 1 ? parts[1] : "").font(.title3).foregroundStyle(.secondary)
                        }
                        Text("can be freed").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 170, alignment: .leading)
                VStack(alignment: .leading, spacing: 16) {
                    if model.scan == nil {
                        heroLine(.secondary, "Let's have a look under the bed", model.isScanning ? model.progress : "No scan yet.")
                    } else if nothing {
                        heroLine(.green, "C'est propre.", "No finished worktree, no forgotten build folder. Go play outside.")
                    } else {
                        ForEach(heroRows, id: \.title) { row in heroLine(row.color, row.title, row.detail) }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func heroLine(_ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 1.5).fill(color.opacity(0.8)).frame(width: 3, height: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title3).monospacedDigit()
                Text(detail).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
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

    private func metric(_ title: String, icon: String, detail: String, value: String,
                        meter: Double? = nil, tint: Color = .primary) -> some View {
        ItemRow(title: title, subtitle: detail) {
            IconTile(symbol: icon, tint: tint == .primary ? .secondary : tint)
        } trailing: {
            HStack(spacing: 12) {
                if let meter { Meter(value: meter, tint: tint == .primary ? Color.primary.opacity(0.55) : tint).frame(width: 90) }
                Text(value).foregroundStyle(.secondary).monospacedDigit().frame(minWidth: 70, alignment: .trailing)
            }
        }
    }

    private var diskRow: some View {
        let s = model.stats
        let used = s.diskTotal > 0 ? 1 - Double(s.diskFree) / Double(s.diskTotal) : 0
        let freeGB = Double(s.diskFree) / 1e9
        let low = freeGB < Double(model.config.minFreeDiskGB)
        // Getting close: under twice the limit, or under a tenth of the disk.
        let tight = freeGB < Double(model.config.minFreeDiskGB) * 2 || used > 0.9
        return metric("Disk", icon: "internaldrive",
                      detail: "\(formatBytes(s.diskFree)) free of \(formatBytes(s.diskTotal))",
                      value: "\(Int((used * 100).rounded()))% used", meter: used, tint: low ? .red : tight ? .orange : .primary)
    }

    private var memoryRow: some View {
        let s = model.stats
        let ratio = s.memTotal > 0 ? Double(s.memUsed) / Double(s.memTotal) : 0
        let tint: Color = s.memoryPressure == "normal" ? .primary : s.memoryPressure == "warning" ? .orange : .red
        return metric("Memory", icon: "memorychip",
                      detail: "\(formatBytes(s.memUsed)) of \(formatBytes(s.memTotal)) · pressure \(s.memoryPressure) · swap \(formatBytes(s.swapUsed))",
                      value: "\(Int((ratio * 100).rounded()))%", meter: ratio, tint: tint)
    }

    private var cpuRow: some View {
        let s = model.stats
        let ratio = s.loadPerCore
        return metric("CPU load", icon: "speedometer",
                      detail: "load \(formatNumber(s.load1)) on \(s.cores) cores · 5 min average \(formatNumber(s.load5))",
                      value: "\(Int((ratio * 100).rounded()))%", meter: min(ratio, 1),
                      tint: ratio > model.config.maxLoadPerCore ? .red : .primary)
    }

    private var agentsRow: some View {
        let agents = model.stats.agents
        let memory = agents.reduce(Int64(0)) { $0 + $1.rssBytes }
        return Button { model.section = .agents } label: {
            metric("Coding agents", icon: "sparkle",
                   detail: agents.isEmpty ? "Quiet in here." : "\(formatBytes(memory)) of memory with their child processes",
                   value: agents.isEmpty ? "none" : "\(agents.count) running")
        }
        .buttonStyle(.plain)
        .help("Open Agents")
    }

    /// Everything cleaned so far and the next step on the way (1 GB, 10 GB, 100 GB, 1 TB...), with the one-click clean.
    private var tidiedCard: some View {
        let total = model.tally.totalBytes
        let next = Milestones.next(total)
        let since = model.tally.since.formatted(date: .abbreviated, time: .omitted)
        let progress = next.map { "\(formatBytes($0 - total)) to go before \(Milestones.label($0))" } ?? "Every step reached. Chapeau."
        return Card(padding: 0) {
            HStack(spacing: 20) {
                ZStack {
                    LinearGradient(colors: [Color.green.opacity(0.35), Color.mint.opacity(0.15)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "trophy.fill").font(.system(size: 34)).foregroundStyle(.green.opacity(0.85))
                }
                .frame(width: 150)
                .frame(maxHeight: .infinity)
                VStack(alignment: .leading, spacing: 6) {
                    Text(total > 0 ? "\(formatBytes(total)) tidied so far" : "Nothing tidied yet").font(Style.title(24)).monospacedDigit()
                    if total > 0 {
                        Text("\(model.tally.cleanups) cleanup\(model.tally.cleanups == 1 ? "" : "s") since \(since)")
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    Meter(value: Milestones.progress(total), tint: .green).frame(maxWidth: 280).padding(.top, 4)
                    Text(progress).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .padding(.vertical, 22)
                Spacer(minLength: 12)
                if !model.everything.isEmpty {
                    if !model.busy.isEmpty { ProgressView().controlSize(.small) }
                    Button(everythingBytes > 0 ? "Clean everything · \(formatBytes(everythingBytes))" : "Clean everything") {
                        confirmingEverything = true
                    }
                    .buttonStyle(.pillLarge)
                    .monospacedDigit()
                    .disabled(!model.busy.isEmpty || model.isScanning)
                    .help("Everything safe, plus the dependency and build folders nothing is using. You confirm first.")
                }
            }
            .padding(.trailing, 22)
        }
        .clipShape(RoundedRectangle(cornerRadius: Style.cardRadius, style: .continuous))
        .fixedSize(horizontal: false, vertical: true)
        .confirmationDialog(
            "Clean \(model.everything.count) item\(model.everything.count == 1 ? "" : "s") (\(formatBytes(everythingBytes)))?",
            isPresented: $confirmingEverything
        ) {
            Button("Coup de balai !", role: .destructive) { model.clean(model.everything) }
        } message: {
            Text(everythingMessage)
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
        return VStack(alignment: .leading, spacing: 6) {
            GroupHeading("Heaviest projects") {
                Text("blue: regenerable").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(top) { p in
                Button {
                    model.selectedProject = p.id
                    model.section = .projects
                } label: {
                    ItemRow(title: p.name,
                            subtitle: [p.stacks.prefix(3).joined(separator: ", "),
                                       p.artifactBytes > 0 ? "\(formatBytes(p.artifactBytes)) regenerable" : "",
                                       "active \(relativeAge(p.lastActivity))"].filter { !$0.isEmpty }.joined(separator: " · ")) {
                        IconTile(symbol: p.isGit ? "folder.badge.gearshape" : "folder")
                    } trailing: {
                        HStack(spacing: 12) {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.quaternary)
                                    Capsule().fill(Color.primary.opacity(0.35))
                                        .frame(width: max(4, geo.size.width * Double(p.sizeBytes) / maxSize))
                                    Capsule().fill(.blue)
                                        .frame(width: max(0, geo.size.width * Double(p.artifactBytes) / maxSize))
                                }
                            }
                            .frame(width: 90, height: 6)
                            Text(formatBytes(p.sizeBytes)).foregroundStyle(.secondary).monospacedDigit()
                                .frame(minWidth: 70, alignment: .trailing)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help("Open \(p.name) in Projects")
            }
        }
    }
}
