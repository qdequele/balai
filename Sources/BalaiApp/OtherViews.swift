import BalaiCore
import SwiftUI

// MARK: Caches

struct CachesView: View {
    @EnvironmentObject var model: AppModel
    @LocalState private var pending: CacheEntry?
    /// Image entries go through a second, explicit review.
    @LocalState private var reviewing: CacheEntry?

    private var groups: [(String, [CacheEntry])] {
        Dictionary(grouping: model.caches, by: \.category)
            .map { ($0.key, $0.value) }
            .sorted { $0.1.reduce(0) { $0 + $1.sizeBytes } > $1.1.reduce(0) { $0 + $1.sizeBytes } }
    }

    var body: some View {
        Group {
            if model.caches.isEmpty {
                if model.cachesLoading || !model.cachesLoaded {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Weighing caches…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    EmptyState(icon: "shippingbox", title: "No caches found", message: "Either very tidy or very new.")
                }
            } else {
                List {
                    ForEach(groups, id: \.0) { category, entries in
                        Section {
                            ForEach(entries) { row($0) }
                        } header: {
                            HStack {
                                Text(category).font(.headline).foregroundStyle(.primary)
                                Spacer()
                                Text(formatBytes(entries.reduce(0) { $0 + $1.sizeBytes })).monospacedDigit()
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .safeAreaInset(edge: .bottom) {
                    HStack {
                        Text("\(formatBytes(model.caches.reduce(0) { $0 + $1.sizeBytes })) in caches, \(formatBytes(model.cleanableCacheBytes)) of it safe to drop")
                            .foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        if model.cachesLoading { ProgressView().controlSize(.small) }
                        Button("Refresh") { model.refreshCaches() }.disabled(model.cachesLoading)
                    }
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(.bar)
                    .overlay(alignment: .top) { Divider() }
                }
            }
        }
        .onAppear { if !model.cachesLoaded { model.refreshCaches() } }
        .confirmationDialog("Clean \(pending?.name ?? "")?",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            presenting: pending) { entry in
            if Caches.imageEntryIDs.contains(entry.id) {
                Button("Review the images…") { reviewing = entry }
            } else {
                Button("Clean \(formatBytes(entry.sizeBytes))", role: .destructive) { model.clean(entry) }
            }
        } message: { entry in
            Text(Caches.imageEntryIDs.contains(entry.id)
                 ? entry.detail + " Next, you will see the exact list of images before anything is removed."
                 : (entry.commandLine.map { "Runs `\($0)`. " } ?? "Empties the folder. ") + entry.detail)
        }
        .sheet(item: $reviewing) { entry in
            ImageRemovalSheet(entry: entry).environmentObject(model)
        }
    }

    private func row(_ entry: CacheEntry) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.name)
                    Badge(text: entry.safety.label, color: entry.safety.color)
                }
                Text(entry.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            SizeText(bytes: entry.sizeBytes)
            if model.busy.contains("cache:\(entry.id)") {
                ProgressView().controlSize(.small).frame(width: 60)
            } else {
                Button("Clean") { pending = entry }
                    .disabled(!entry.canClean)
                    .frame(width: 60)
                    .help(entry.canClean ? (entry.commandLine ?? "Empties the folder") : "Informational: clean it with its own tool")
            }
        }
        .padding(.vertical, 3)
        .contextMenu {
            ForEach(entry.paths, id: \.self) { path in
                Button("Reveal \(Paths.tilde(path))") { reveal(path) }
            }
        }
    }
}

/// Second confirmation for removing Docker images: the exact list, fetched now.
struct ImageRemovalSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let entry: CacheEntry
    @LocalState private var items: [Caches.ImageRemoval]?
    @LocalState private var failed = false

    private var total: Int64 { (items ?? []).reduce(0) { $0 + $1.uniqueBytes } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Remove \(entry.name.lowercased())?").font(.headline)
                if entry.id == "docker-images" {
                    Text("These are current, usable images that no container uses right now. Each one will have to be pulled or rebuilt the next time you need it.")
                        .foregroundStyle(.orange)
                } else {
                    Text("Older builds of the same Compose services, and untagged leftovers of rebuilds. The newest build of each service is kept.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            Divider()
            Group {
                if let items {
                    if items.isEmpty {
                        EmptyState(icon: "shippingbox", title: "Nothing to remove", message: "No image matches right now.")
                    } else {
                        List(items) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.name).lineLimit(1).truncationMode(.middle)
                                    Text("created \(relativeAge(item.created))").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                SizeText(bytes: item.sizeBytes)
                            }
                        }
                        .listStyle(.inset)
                    }
                } else if failed {
                    EmptyState(icon: "exclamationmark.triangle", title: "Could not list the images",
                               message: "Docker did not answer, so nothing can be removed from here.")
                } else {
                    VStack(spacing: 8) { ProgressView(); Text("Listing images…").foregroundStyle(.secondary) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                if let items, !items.isEmpty {
                    Text("\(items.count) image\(items.count == 1 ? "" : "s") · frees at least \(formatBytes(total))")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Remove \(items?.count ?? 0) image\((items?.count ?? 0) == 1 ? "" : "s")", role: .destructive) {
                    if let items { model.removeImages(entry, items: items) }
                    dismiss()
                }
                .disabled((items ?? []).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 640, height: 520)
        .task {
            let id = entry.id
            if AppModel.isDemo {
                items = DemoData.images(for: id)
                return
            }
            let result = await Task.detached(priority: .userInitiated) { Caches.imagesToRemove(id) }.value
            if let result { items = result } else { failed = true }
        }
    }
}

// MARK: Agents

struct AgentsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle("Coding agent sessions",
                             trailing: model.stats.agents.isEmpty ? nil : formatBytes(model.stats.agents.reduce(0) { $0 + $1.rssBytes }))
                if model.stats.agents.isEmpty {
                    Card { Text("No coding agent is running. Quiet in here.").foregroundStyle(.secondary) }
                } else {
                    ForEach(model.stats.agents) { session in
                        Card {
                            HStack(spacing: 14) {
                                Image(systemName: "cpu").font(.title2).foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(session.agent).fontWeight(.medium)
                                        if let launcher = session.launcher { Badge(text: launcher, color: .secondary) }
                                    }
                                    Text(session.cwd.map(Paths.tilde) ?? "unknown folder")
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                    Text("pid \(session.pid) · \(session.processCount) process\(session.processCount == 1 ? "" : "es")"
                                         + (session.heaviestChild.map { " · heaviest child: \($0)" } ?? ""))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(formatBytes(session.rssBytes)).monospacedDigit().fontWeight(.medium)
                                    Text(String(format: "%.0f%% CPU", session.cpu)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                        }
                    }
                }
                SectionTitle("Heaviest processes")
                Card {
                    VStack(spacing: 6) {
                        ForEach(model.stats.topProcesses) { p in
                            HStack {
                                Text(p.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                Text("pid \(p.pid)").font(.caption).foregroundStyle(.tertiary).monospacedDigit()
                                Text(String(format: "%.0f%%", p.cpu)).monospacedDigit().foregroundStyle(.secondary)
                                    .frame(width: 50, alignment: .trailing)
                                Text(formatBytes(p.rssBytes)).monospacedDigit().frame(width: 90, alignment: .trailing)
                            }
                            .font(.callout)
                            .help(p.args)
                        }
                    }
                }
                Text("Memory is resident size, summed over each agent's child processes (language servers, builds, test runners).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(20)
        }
        .task {
            while !Task.isCancelled {
                await model.refreshStats()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }
}

// MARK: Optimizations

struct TipsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Settings that keep coding agents from eating the machine. Each one changes a single config file, and only when you click.")
                    .foregroundStyle(.secondary)
                ForEach(model.tips) { TipCard(tip: $0) }
            }
            .padding(20)
        }
        .task { await model.refreshTips() }
        .sheet(isPresented: $model.showBackupSheet) { BackupSheet().environmentObject(model) }
    }
}

/// Pick which git projects to leave out of Time Machine. Only projects fully recoverable
/// from their remote are preselected; the others show what would no longer be backed up.
struct BackupSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @LocalState private var selected = Set<String>()
    @LocalState private var confirming = false

    private var projects: [Project] {
        let rank: [BackupSafety.Level: Int] = [.recoverable: 0, .partly: 1, .localOnly: 2]
        return (model.scan?.projects ?? []).filter { $0.backup != nil }.sorted {
            let a = rank[$0.backup!.level] ?? 3, b = rank[$1.backup!.level] ?? 3
            return a != b ? a < b : Backup.savedBytes($0) > Backup.savedBytes($1)
        }
    }
    private var chosen: [Project] { projects.filter { selected.contains($0.path) } }
    private var chosenPartly: [Project] { chosen.filter { $0.backup?.level == .partly } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Keep clonable projects out of Time Machine").font(.headline)
                Text("An excluded project is not backed up at all: only what is on its remote survives a lost Mac. Projects with local-only work are not selected; tick them only if you accept losing that work.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            List {
                ForEach(projects) { row($0) }
            }
            .listStyle(.inset)
            Divider()
            HStack {
                Text("\(chosen.count) selected · \(formatBytes(chosen.reduce(0) { $0 + Backup.savedBytes($1) })) less to back up")
                    .foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Exclude from Time Machine") {
                    if chosenPartly.isEmpty { apply(force: false) } else { confirming = true }
                }
                .buttonStyle(.borderedProminent)
                .disabled(chosen.isEmpty)
            }
            .padding(16)
        }
        .frame(width: 760, height: 580)
        .onAppear {
            selected = Set(projects.filter { $0.backup?.level == .recoverable && !model.backupExcluded.contains($0.path) }.map(\.path))
        }
        .confirmationDialog("Exclude \(chosenPartly.count) project\(chosenPartly.count == 1 ? "" : "s") with local-only work?",
                            isPresented: $confirming) {
            Button("Exclude anyway", role: .destructive) { apply(force: true) }
        } message: {
            Text(chosenPartly.prefix(5).map { "\($0.name): \($0.backup!.reasons.joined(separator: "; "))" }.joined(separator: "\n")
                 + "\nThis work would no longer be in any backup.")
        }
    }

    private func apply(force: Bool) {
        model.setBackup(chosen, excluded: true, force: force)
        dismiss()
    }

    private func row(_ p: Project) -> some View {
        let b = p.backup!
        let excluded = model.backupExcluded.contains(p.path)
        return HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(
                get: { selected.contains(p.path) },
                set: { on in if on { selected.insert(p.path) } else { selected.remove(p.path) } }))
                .toggleStyle(.checkbox).labelsHidden()
                .disabled(b.level == .localOnly || excluded)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.name)
                    Badge(text: b.level.label, color: b.level.color)
                    if excluded { Badge(text: "excluded", color: .purple) }
                }
                if !b.reasons.isEmpty {
                    Text(b.reasons.joined(separator: " · "))
                        .font(.caption).foregroundStyle(b.level == .partly ? Color.orange : Color.secondary).lineLimit(2)
                }
            }
            Spacer()
            SizeText(bytes: Backup.savedBytes(p))
            if excluded {
                if model.busy.contains("backup:\(p.path)") {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Include again") { model.setBackup([p], excluded: false) }
                }
            }
        }
        .padding(.vertical, 2)
    }
}

struct TipCard: View {
    @EnvironmentObject var model: AppModel
    let tip: Optimization
    @LocalState private var showSnippet = false
    @LocalState private var copied = false

    private var badge: (String, Color) {
        switch tip.state {
        case .applied: return ("applied", .green)
        case .available: return ("available", .blue)
        case .unavailable: return ("unavailable", .secondary)
        case .info: return ("tip", .teal)
        }
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(tip.title).font(.headline)
                    Badge(text: badge.0, color: badge.1)
                    if !tip.note.isEmpty {
                        Text(tip.note).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    if model.busy.contains("tip:\(tip.id)") {
                        ProgressView().controlSize(.small)
                    } else if tip.id == "tm-projects", let label = tip.actionLabel {
                        Button(label) { model.showBackupSheet = true }
                    } else if tip.state == .available, let label = tip.actionLabel {
                        Button(label) { model.apply(tip) }
                    } else if tip.state == .applied, let label = tip.removeLabel {
                        Button(label) { model.apply(tip, remove: true) }
                    }
                }
                Text(tip.summary)
                Text(tip.detail).font(.callout).foregroundStyle(.secondary)
                if let snippet = tip.snippet {
                    HStack {
                        Button(showSnippet ? "Hide snippet" : "Show snippet") { showSnippet.toggle() }
                        Button(copied ? "Copied" : "Copy") {
                            copyToClipboard(snippet)
                            copied = true
                        }
                    }
                    .buttonStyle(.link)
                    if showSnippet {
                        Text(snippet)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }
}
