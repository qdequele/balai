import BalaiCore
import SwiftUI

struct OverviewView: View {
    @EnvironmentObject var model: AppModel

    private let columns = [GridItem(.adaptive(minimum: 200), spacing: 12)]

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
        .task {
            model.refreshTally()  // a scheduled `balai auto` or an agent may have cleaned meanwhile
            while !Task.isCancelled {
                await model.refreshStats()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var hero: some View {
        Card {
            HStack(spacing: 16) {
                Image(systemName: model.finished.isEmpty ? "bed.double.fill" : "bed.double")
                    .font(.system(size: 34))
                    .foregroundStyle(.tint)
                    .frame(width: 52)
                VStack(alignment: .leading, spacing: 4) {
                    if model.scan == nil {
                        Text("Let's have a look under the bed").font(.title2.weight(.semibold))
                        Text(model.isScanning ? model.progress : "No scan yet.").foregroundStyle(.secondary)
                    } else if model.finished.isEmpty {
                        Text("C'est propre.").font(.title2.weight(.semibold))
                        Text("No finished worktree, no forgotten build folder. Go play outside.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(formatBytes(model.safeBytes)) to tidy up").font(.title2.weight(.semibold))
                        Text("\(model.finished.count) finished worktrees, merged branches and forgotten build folders.")
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if !model.finished.isEmpty {
                    Button("Show me") { model.section = .tidy }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
            }
        }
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
        let low = Double(s.diskFree) / 1e9 < Double(model.config.minFreeDiskGB)
        return metric("Disk", icon: "internaldrive", value: "\(formatBytes(s.diskFree)) free",
                      detail: "of \(formatBytes(s.diskTotal))", meter: used, tint: low ? .red : .accentColor)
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
        return metric("CPU load", icon: "speedometer", value: String(format: "%.2f", s.load1),
                      detail: "\(s.cores) cores · 5 min average \(String(format: "%.2f", s.load5))",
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
        let artifacts = scan.projects.reduce(Int64(0)) { $0 + $1.artifacts.reduce(0) { $0 + $1.sizeBytes } }
        let worktrees = scan.projects.reduce(Int64(0)) { $0 + $1.worktreeBytes }
        let total = scan.projects.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let rows: [(String, Int64, Color)] = [
            ("Dependencies and build output", artifacts, .blue),
            ("Worktrees", worktrees, .purple),
            ("Sources, history and the rest", max(0, total - artifacts - worktrees), .gray),
        ]
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("What your projects weigh", trailing: formatBytes(total))
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(rows, id: \.0) { row in
                            RoundedRectangle(cornerRadius: 3).fill(row.2)
                                .frame(width: max(2, geo.size.width * Double(row.1) / Double(max(total, 1))))
                        }
                    }
                }
                .frame(height: 10)
                HStack(spacing: 18) {
                    ForEach(rows, id: \.0) { row in
                        HStack(spacing: 6) {
                            Circle().fill(row.2).frame(width: 8, height: 8)
                            Text(row.0).foregroundStyle(.secondary)
                            Text(formatBytes(row.1)).monospacedDigit()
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
        let top = Array(scan.projects.prefix(6))
        let maxSize = Double(top.first?.sizeBytes ?? 1)
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Heaviest projects")
                ForEach(top) { p in
                    HStack(spacing: 12) {
                        Text(p.name).lineLimit(1).frame(width: 170, alignment: .leading)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.quaternary)
                                    .frame(width: max(4, geo.size.width * Double(p.sizeBytes) / maxSize))
                                Capsule().fill(.blue)
                                    .frame(width: max(0, geo.size.width * Double(p.artifactBytes) / maxSize))
                            }
                        }
                        .frame(height: 6)
                        Text(formatBytes(p.sizeBytes)).monospacedDigit().frame(width: 80, alignment: .trailing)
                    }
                    .font(.callout)
                }
                Text("Blue is regenerable: dependencies, build output, caches.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
