import RTCCore
import SwiftUI

// MARK: Caches

struct CachesView: View {
    @EnvironmentObject var model: AppModel
    @LocalState private var pending: CacheEntry?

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
            Button("Clean \(formatBytes(entry.sizeBytes))", role: .destructive) { model.clean(entry) }
        } message: { entry in
            Text((entry.commandLine.map { "Runs `\($0)`. " } ?? "Empties the folder. ") + entry.detail)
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
