import RTCCore
import SwiftUI

struct TidyView: View {
    @EnvironmentObject var model: AppModel
    @LocalState private var confirming = false

    private var safe: [Candidate] { model.candidates.filter { $0.confidence == .safe } }
    private var review: [Candidate] { model.candidates.filter { $0.confidence == .review } }
    /// Already sorted by size by `Candidates.compute`.
    private var dependencies: [Candidate] { model.candidates.filter { $0.confidence == .dependencies } }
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
        if model.candidates.isEmpty && model.deletedBranches.isEmpty && model.lastAutoRun == nil {
            EmptyState(
                icon: "bed.double.fill",
                title: model.scan == nil ? "Nothing scanned yet" : "C'est propre.",
                message: model.scan == nil
                    ? "Run a scan to find finished worktrees and forgotten build folders."
                    : "No merged worktree, no stale build folder. Projects untouched for \(model.config.staleDays) days will show up here.")
        } else {
            List {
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
                            Text("Branches deleted by Range ta chambre. Restore recreates the branch at its last commit.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }
                if !dependencies.isEmpty {
                    Section {
                        ForEach(dependencies) { CandidateRow(candidate: $0) }
                    } header: {
                        header("Worktree dependencies",
                               "node_modules, target… inside worktrees you keep. The worktree, its branch and uncommitted work stay; reinstall or rebuild before working there again.",
                               dependencies)
                    }
                }
            }
            .listStyle(.inset)
            .safeAreaInset(edge: .bottom) { footer }
            .confirmationDialog(
                "Clean \(chosen.count) item\(chosen.count == 1 ? "" : "s") (\(formatBytes(model.selectedBytes)))?",
                isPresented: $confirming
            ) {
                Button("Range ta chambre !", role: .destructive) { model.clean(chosen) }
            } message: {
                Text(confirmationMessage)
            }
        }
    }

    private func header(_ title: String, _ subtitle: String, _ items: [Candidate]) -> some View {
        let ids = Set(items.map(\.id))
        let all = ids.isSubset(of: model.selected)
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(formatBytes(items.reduce(0) { $0 + $1.sizeBytes })).monospacedDigit().foregroundStyle(.secondary)
            Button(all ? "Select none" : "Select all") {
                if all { model.selected.subtract(ids) } else { model.selected.formUnion(ids) }
            }
            .buttonStyle(.link)
        }
        .padding(.vertical, 4)
    }

    private var footer: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(chosen.count) selected").fontWeight(.medium)
                Text("\(formatBytes(model.selectedBytes)) to free").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            if !model.busy.isEmpty { ProgressView().controlSize(.small) }
            Button("Range ta chambre !") { confirming = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(chosen.isEmpty || !model.busy.isEmpty)
        }
        .padding(.horizontal, 20)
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
                Text("deleted \(entry.date.formatted(date: .abbreviated, time: .shortened)) at \(entry.tip.map { String($0.prefix(10)) } ?? "?")")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
        case .artifact: return candidate.title
        case .worktree: return "\(candidate.projectName) · \(candidate.title)"
        case .branch: return "\(candidate.projectName) · \(candidate.title)"
        }
    }

    private var subtitle: String {
        switch candidate.kind {
        case .artifact: return candidate.confidence == .dependencies ? "\(candidate.projectName) · \(candidate.detail)" : candidate.detail
        case .worktree:
            return "Worktree · \(candidate.detail)" + (candidate.deleteBranch ? " · branch deleted too" : " · branch kept")
        case .branch: return "Local branch · \(candidate.detail)"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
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
            Spacer()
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
