import BalaiCore
import SwiftUI

struct TidyView: View {
    @EnvironmentObject var model: AppModel
    @LocalState private var confirming = false
    /// Quick filters of the opt-in section.
    @LocalState private var kindFilter: ArtifactKind?
    @LocalState private var untouchedDays = 0

    private var safe: [Candidate] { model.candidates.filter { $0.confidence == .safe } }
    private var review: [Candidate] { model.candidates.filter { $0.confidence == .review } }
    /// Already sorted by size by `Candidates.compute`.
    private var dependencies: [Candidate] { model.candidates.filter { $0.confidence == .dependencies } }
    private var shownDependencies: [Candidate] {
        Candidates.filter(dependencies, kinds: kindFilter.map { [$0] }, untouchedDays: untouchedDays > 0 ? untouchedDays : nil)
    }
    private var chosen: [Candidate] { model.candidates.filter { model.selected.contains($0.id) } }

    private func count(_ kind: Candidate.Kind) -> Int { chosen.filter { $0.kind == kind }.count }

    private var confirmationMessage: String {
        var parts: [String] = []
        let folders = count(.artifact), worktrees = count(.worktree)
        let branches = count(.branch) + chosen.filter { $0.kind == .worktree && $0.deleteBranch }.count
        parts.append("\(folders) build or dependency folder\(folders == 1 ? "" : "s") deleted for good (regenerable).")
        parts.append("\(worktrees) worktree\(worktrees == 1 ? "" : "s") removed without --force: git refuses if anything is uncommitted.")
        parts.append("\(branches) local branch\(branches == 1 ? "" : "es") deleted: restorable from Recently deleted.")
        return parts.joined(separator: "\n")
    }

    var body: some View {
        ReadableWidth { margin in content(margin: margin) }
    }

    @ViewBuilder private func content(margin: CGFloat) -> some View {
        if model.candidates.isEmpty && model.deletedBranches.isEmpty && model.lastAutoRun == nil && model.staleExclusions.isEmpty {
            EmptyState(
                icon: "bed.double.fill",
                title: model.scan == nil ? "Nothing scanned yet" : "C'est propre.",
                message: model.scan == nil
                    ? "Run a scan to find finished worktrees and forgotten build folders."
                    : "No merged worktree, no stale build folder. Projects untouched for \(model.config.staleDays) days will show up here.")
        } else {
            List {
                if !model.staleExclusions.isEmpty {
                    Section {
                        ForEach(model.staleExclusions) { p in
                            HStack(spacing: 10) {
                                Image(systemName: "externaldrive.badge.exclamationmark").foregroundStyle(.orange).frame(width: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name)
                                    Text(p.backup?.reasons.joined(separator: " · ") ?? "").font(.caption).foregroundStyle(.orange).lineLimit(2)
                                }
                                Spacer()
                                if model.busy.contains("backup:\(p.path)") {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Button("Include again") { model.setBackup([p], excluded: false) }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Excluded from backup but has local-only work").font(.headline).foregroundStyle(.primary)
                            Text("These projects are left out of Time Machine, and now hold work their remote does not have.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }
                if !safe.isEmpty {
                    Section {
                        ForEach(safe) { CandidateRow(candidate: $0) }
                    } header: {
                        header("Safe to clean", "Merged work and regenerable folders. Nothing is lost.", safe)
                    }
                }
                if !review.isEmpty {
                    Section {
                        ForEach(review) { CandidateRow(candidate: $0) }
                    } header: {
                        header("Worth a look", "Only the worktree folder is removed; the branch and its commits stay.", review)
                    }
                }
                if !dependencies.isEmpty {
                    Section {
                        if shownDependencies.isEmpty {
                            Text("No folder matches these filters.").foregroundStyle(.secondary)
                        }
                        ForEach(shownDependencies) { CandidateRow(candidate: $0) }
                    } header: {
                        dependenciesHeader
                    }
                }
                if !model.deletedBranches.isEmpty || model.lastAutoRun != nil {
                    Section {
                        if let run = model.lastAutoRun {
                            HStack(spacing: 10) {
                                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary).frame(width: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Automatic tidy, \(run.date.formatted(date: .abbreviated, time: .shortened))")
                                    Text([run.note ?? "", run.result == "ok" ? "" : run.result].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                SizeText(bytes: run.bytes ?? 0)
                            }
                            .padding(.vertical, 2)
                        }
                        ForEach(model.deletedBranches.prefix(20)) { RestoreRow(entry: $0) }
                    } header: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Recently deleted").font(.headline).foregroundStyle(.primary)
                            Text("History: branches deleted by Balai. Restore recreates the branch at its last commit.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .listStyle(.inset)
            .padding(.horizontal, margin)
            .background(Layout.listBackground)
            .safeAreaInset(edge: .bottom) { footer(margin: margin) }
            .confirmationDialog(
                "Clean \(chosen.count) item\(chosen.count == 1 ? "" : "s") (\(formatBytes(model.selectedBytes)))?",
                isPresented: $confirming
            ) {
                Button("Coup de balai !", role: .destructive) { model.clean(chosen) }
            } message: {
                Text(confirmationMessage)
            }
        }
    }

    private func header(_ title: String, _ subtitle: String, _ items: [Candidate]) -> some View {
        let ids = Set(items.map(\.id))
        let all = ids.isSubset(of: model.selected)
        let bytes = items.reduce(Int64(0)) { $0 + $1.sizeBytes }
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            // Branches weigh nothing: no "0 bytes" next to them.
            if bytes > 0 { Text(formatBytes(bytes)).monospacedDigit().foregroundStyle(.secondary) }
            Button(all ? "Select none" : "Select all") {
                if all { model.selected.subtract(ids) } else { model.selected.formUnion(ids) }
            }
            .buttonStyle(.link)
        }
        .padding(.vertical, 4)
    }

    private var dependenciesHeader: some View {
        let shown = shownDependencies
        let selectable = Candidates.selectable(shown)
        let ids = Set(selectable.map(\.id))
        let allShown = !ids.isEmpty && ids.isSubset(of: model.selected)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Dependencies and build folders").font(.headline).foregroundStyle(.primary)
                    Text("node_modules, .next, target, .venv… of projects and worktrees you are still using. Nothing else is touched; reinstall or rebuild before working there again.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(formatBytes(dependencies.reduce(0) { $0 + $1.sizeBytes })).monospacedDigit().foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Picker("Kind", selection: $kindFilter) {
                    Text("All kinds").tag(ArtifactKind?.none)
                    Text("Dependencies").tag(ArtifactKind?.some(.deps))
                    Text("Build output").tag(ArtifactKind?.some(.build))
                    Text("Caches").tag(ArtifactKind?.some(.cache))
                    Text("Virtualenvs").tag(ArtifactKind?.some(.venv))
                }
                .fixedSize()
                Picker("Untouched for", selection: $untouchedDays) {
                    Text("Any age").tag(0)
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                }
                .fixedSize()
                Spacer()
                Text("\(shown.count) shown · \(formatBytes(shown.reduce(0) { $0 + $1.sizeBytes }))")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Button(allShown ? "Select none" : "Select all shown") {
                    if allShown { model.selected.subtract(ids) } else { model.selected.formUnion(ids) }
                }
                .buttonStyle(.link)
                .disabled(ids.isEmpty)
                .help("Folders marked “in use” are left out; tick them by hand if you mean it.")
            }
            .font(.callout)
        }
        .padding(.vertical, 4)
    }

    private func footer(margin: CGFloat) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(chosen.isEmpty ? "Nothing selected" : "\(chosen.count) selected").fontWeight(.medium)
                Text(chosen.isEmpty ? "Tick what should go." : "You confirm before anything is deleted.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !model.busy.isEmpty { ProgressView().controlSize(.small) }
            // The amount is on the button: what the click frees.
            Button(model.selectedBytes > 0 ? "Coup de balai · \(formatBytes(model.selectedBytes))" : "Coup de balai !") { confirming = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .monospacedDigit()
                .disabled(chosen.isEmpty || !model.busy.isEmpty)
        }
        .padding(.horizontal, 20 + margin)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

struct RestoreRow: View {
    @EnvironmentObject var model: AppModel
    let entry: JournalEntry

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.backward").foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text("\((entry.repo as NSString).lastPathComponent) · \(entry.branch ?? "?")").lineLimit(1).truncationMode(.middle)
                Text("deleted \(relativeAge(entry.date)) · \(entry.tip.map { String($0.prefix(7)) } ?? "?")")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help("Deleted \(entry.date.formatted(date: .abbreviated, time: .shortened)) at commit \(entry.tip ?? "?")")
            }
            Spacer()
            if model.busy.contains("restore:\(entry.id)") {
                ProgressView().controlSize(.small)
            } else {
                Button("Restore") { model.restore(entry) }
            }
        }
        .padding(.vertical, 2)
    }
}

struct CandidateRow: View {
    @EnvironmentObject var model: AppModel
    let candidate: Candidate

    private var icon: String {
        switch candidate.kind {
        case .worktree: return "arrow.triangle.branch"
        case .branch: return "tag"
        case .artifact: return "shippingbox"
        }
    }

    private var title: String {
        switch candidate.kind {
        case .artifact: return "\(candidate.projectName) · \(folder)"
        case .worktree: return "\(candidate.projectName) · \(candidate.title)"
        case .branch: return "\(candidate.projectName) · \(candidate.title)"
        }
    }

    /// The folder as seen from its checkout: `target`, `apps/web/node_modules`. The full path is in the tooltip.
    private var folder: String {
        let name = (candidate.path as NSString).lastPathComponent
        guard candidate.path.hasPrefix(candidate.repoPath + "/") else { return name }
        var parts = candidate.path.dropFirst(candidate.repoPath.count + 1).split(separator: "/").map(String.init)
        // Inside a linked worktree kept under the project (`.claude/worktrees/<name>/...`): drop that prefix.
        if let i = parts.firstIndex(of: "worktrees"), i + 2 < parts.count { parts.removeFirst(i + 2) }
        return parts.isEmpty ? name : parts.joined(separator: "/")
    }

    /// Worked in during the last day: someone, or an agent, may be building there right now.
    private var activeToday: Bool {
        guard candidate.confidence == .dependencies, let last = candidate.ownerActivity else { return false }
        return Date().timeIntervalSince(last) < 86400
    }

    private var subtitle: String {
        switch candidate.kind {
        case .artifact: return candidate.detail
        case .worktree:
            return "Worktree · \(candidate.detail)" + (candidate.deleteBranch ? " · branch deleted too" : " · branch kept")
        case .branch: return "Local branch · \(candidate.detail)"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Toggle(title, isOn: Binding(
                get: { model.selected.contains(candidate.id) },
                set: { on in
                    if on { model.selected.insert(candidate.id) } else { model.selected.remove(candidate.id) }
                }))
            .toggleStyle(.checkbox)
            .labelsHidden()
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .help(Paths.tilde(candidate.path))
            Spacer()
            if candidate.inUse {
                Badge(text: "in use", color: .orange)
                    .help("A process runs in this checkout: deleting its dependencies can break a running dev server.")
            } else if activeToday {
                Badge(text: "active today", color: .orange)
                    .help("This checkout was worked in today. Deleting the folder forces a reinstall or a full rebuild, maybe in the middle of an agent's work.")
            }
            if model.busy.contains(candidate.id) { ProgressView().controlSize(.small) }
            SizeText(bytes: candidate.sizeBytes)
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Reveal in Finder") { reveal(candidate.path) }
            Button("Copy Path") { copyToClipboard(candidate.path) }
        }
    }
}
