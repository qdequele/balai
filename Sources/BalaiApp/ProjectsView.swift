import BalaiCore
import SwiftUI

extension Project {
    var lastActivityValue: Date { lastActivity ?? .distantPast }
    var stackLabel: String { stacks.joined(separator: ", ") }
    var worktreeCount: Int { worktrees.count }
}

struct ProjectsView: View {
    @EnvironmentObject var model: AppModel
    @LocalState private var search = ""
    @LocalState private var sort = [KeyPathComparator(\Project.sizeBytes, order: .reverse)]

    private var projects: [Project] {
        let all = model.scan?.projects ?? []
        let filtered = search.isEmpty ? all : all.filter {
            $0.path.localizedCaseInsensitiveContains(search) || $0.stackLabel.localizedCaseInsensitiveContains(search)
        }
        return filtered.sorted(using: sort)
    }

    private var selectedProject: Project? {
        model.scan?.projects.first { $0.id == model.selectedProject }
    }

    var body: some View {
        if model.scan == nil {
            EmptyState(icon: "folder", title: "No projects yet",
                       message: model.isScanning ? model.progress : "Run a scan to list your projects.")
        } else {
            HSplitView {
                // Both minimums fit in the 900 pt minimum window width, and the table keeps all its columns.
                table.frame(minWidth: 520)
                Group {
                    if let project = selectedProject {
                        // A fresh detail per project, so a pending confirmation never carries over.
                        ProjectDetail(project: project).id(project.id)
                    } else {
                        EmptyState(icon: "sidebar.right", title: "Pick a project",
                                   message: "See its build folders, worktrees and branches.")
                    }
                }
                .frame(minWidth: 360, idealWidth: 420, maxWidth: 560)
            }
            .searchable(text: $search, prompt: "Filter projects")
        }
    }

    private var table: some View {
        Table(projects, selection: $model.selectedProject, sortOrder: $sort) {
            TableColumn("Project", value: \.name) { p in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(p.name)
                        if p.dirtyFiles > 0 {
                            Label("\(p.dirtyFiles)", systemImage: "pencil")
                                .labelStyle(.titleAndIcon)
                                .font(.caption2.weight(.medium)).monospacedDigit()
                                .foregroundStyle(.orange)
                                .fixedSize()
                                .help("\(p.dirtyFiles) uncommitted file\(p.dirtyFiles == 1 ? "" : "s") in the main checkout")
                        }
                    }
                    Text(Paths.tilde((p.path as NSString).deletingLastPathComponent))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            .width(min: 150, ideal: 220)
            TableColumn("Last activity", value: \.lastActivityValue) { p in
                Text(relativeAge(p.lastActivity))
                    .foregroundStyle(p.isStale(days: model.config.staleDays) ? .orange : .secondary)
            }
            .width(min: 80, ideal: 100)
            TableColumn("Worktrees", value: \.worktreeCount) { p in
                // Same dash as the empty sizes next to it.
                Text(p.worktrees.isEmpty ? "–" : "\(p.worktrees.count)").monospacedDigit()
                    .foregroundStyle(p.worktrees.isEmpty ? .tertiary : .primary)
            }
            .width(min: 50, ideal: 70)
            TableColumn("Regenerable", value: \.artifactBytes) { p in SizeText(bytes: p.artifactBytes) }
                .width(min: 70, ideal: 90)
            TableColumn("Total", value: \.sizeBytes) { p in SizeText(bytes: p.sizeBytes) }
                .width(min: 70, ideal: 90)
        }
        .contextMenu(forSelectionType: Project.ID.self) { ids in
            if let id = ids.first {
                Button("Reveal in Finder") { reveal(id) }
                Button("Copy Path") { copyToClipboard(id) }
            }
        }
    }
}

struct ProjectDetail: View {
    @EnvironmentObject var model: AppModel
    let project: Project
    @LocalState private var pendingArtifact: Artifact?
    @LocalState private var pendingWorktree: Worktree?
    @LocalState private var pendingBranch: BranchInfo?
    @LocalState private var confirmingBackupExclusion = false
    /// Worktrees whose dependency and build folders are about to be deleted.
    @LocalState private var pendingDeps: [Worktree]?

    private var worktreesWithDeps: [Worktree] {
        project.worktrees.filter { $0.verdict != .prunable && $0.artifactBytes > 0 }
    }

    private var doneBranches: [BranchInfo] {
        project.branches.filter { $0.verdict == .done && $0.worktreePath == nil }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if !project.artifacts.isEmpty {
                    group("Build and dependency folders", trailing: formatBytes(project.artifacts.reduce(0) { $0 + $1.sizeBytes })) {
                        ForEach(project.artifacts) { artifactRow($0) }
                    }
                }
                if !project.worktrees.isEmpty {
                    group("Worktrees", trailing: formatBytes(project.worktreeBytes)) {
                        ForEach(project.worktrees) { worktreeRow($0) }
                    }
                    if !worktreesWithDeps.isEmpty {
                        Button("Clean all worktree dependencies (\(formatBytes(worktreesWithDeps.reduce(0) { $0 + $1.artifactBytes })))") {
                            pendingDeps = worktreesWithDeps
                        }
                        .disabled(worktreesWithDeps.contains { w in w.artifacts.contains { model.busy.contains("artifact:\($0.path)") } })
                        .help("Delete node_modules, target… in every worktree of this project. Worktrees and branches stay.")
                    }
                }
                if !doneBranches.isEmpty {
                    group("Merged branches", trailing: "\(doneBranches.count)") {
                        ForEach(doneBranches) { branchRow($0) }
                    }
                }
                if project.artifacts.isEmpty && project.worktrees.isEmpty && doneBranches.isEmpty {
                    Text("Nothing to tidy here.").foregroundStyle(.secondary)
                }
            }
            .padding(16)
        }
        // `presenting:` hands the item to the actions: the isPresented binding may be
        // reset (clearing the pending item) before a button's action runs.
        .confirmationDialog("Delete \(pendingArtifact.map { Paths.tilde($0.path) } ?? "")?",
                            isPresented: Binding(get: { pendingArtifact != nil }, set: { if !$0 { pendingArtifact = nil } }),
                            presenting: pendingArtifact) { a in
            Button("Delete \(formatBytes(a.sizeBytes))", role: .destructive) { model.delete(a, in: project) }
        } message: { _ in
            Text("The folder is deleted for good. Your package manager or build tool recreates it.")
        }
        .confirmationDialog("Remove worktree \(pendingWorktree?.name ?? "")?",
                            isPresented: Binding(get: { pendingWorktree != nil }, set: { if !$0 { pendingWorktree = nil } }),
                            presenting: pendingWorktree) { w in
            Button("Remove worktree", role: .destructive) { model.clean([candidate(for: w)]) }
        } message: { w in
            Text(w.verdict == .done
                 ? "Its work is merged: the folder and the local branch are removed."
                 : "Only the folder is removed; the branch and its commits stay. Git refuses if anything is uncommitted.")
        }
        .confirmationDialog(depsTitle,
                            isPresented: Binding(get: { pendingDeps != nil }, set: { if !$0 { pendingDeps = nil } }),
                            presenting: pendingDeps) { worktrees in
            Button("Delete \(formatBytes(worktrees.reduce(0) { $0 + $1.artifactBytes }))", role: .destructive) {
                model.deleteDependencies(of: worktrees, in: project)
            }
        } message: { worktrees in
            let names = worktrees.flatMap { $0.artifacts.map(\.name) }
            Text("Deletes \(Set(names).sorted().joined(separator: ", ")) (\(names.count) folder\(names.count == 1 ? "" : "s")). "
                 + "The worktree\(worktrees.count == 1 ? "" : "s"), branches and uncommitted work are kept; reinstall or rebuild before working there again"
                 + (worktrees.contains { $0.isLocked || $0.verdict == .locked } ? ". A locked worktree is probably in use by an agent." : "."))
        }
        .confirmationDialog("Delete branch \(pendingBranch?.name ?? "")?",
                            isPresented: Binding(get: { pendingBranch != nil }, set: { if !$0 { pendingBranch = nil } }),
                            presenting: pendingBranch) { b in
            Button("Delete branch", role: .destructive) {
                model.clean([Candidate(
                    id: "branch:\(project.path)#\(b.name)", kind: .branch, confidence: .safe, title: b.name,
                    detail: b.reason, projectName: project.name, repoPath: project.path, path: project.path,
                    branch: b.name, sizeBytes: 0, deleteBranch: true, forceDeleteBranch: b.branchFullyMerged)])
            }
        } message: { b in
            Text("Only the local branch is deleted: \(b.reason). Nothing unmerged is lost.")
        }
    }

    /// Time Machine state of the whole project, with a toggle.
    private func backupRow(_ b: BackupSafety) -> some View {
        let excluded = model.backupExcluded.contains(project.path)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: excluded ? "externaldrive.badge.xmark" : "externaldrive.badge.checkmark")
                    .foregroundStyle(.secondary)
                Badge(text: excluded ? "not in Time Machine" : "backed up", color: excluded ? .purple : .secondary)
                Badge(text: b.level.label, color: b.level.color)
                Spacer()
            }
            if !b.reasons.isEmpty {
                Text(b.reasons.joined(separator: " · "))
                    .font(.caption).foregroundStyle(excluded && b.level != .recoverable ? Color.orange : Color.secondary)
                    .lineLimit(3).truncationMode(.tail)
                    .help(b.reasons.joined(separator: "\n"))
            }
            // On its own line and bordered: it reads as a button, and never wraps.
            if model.busy.contains("backup:\(project.path)") {
                ProgressView().controlSize(.small)
            } else if excluded {
                Button("Include in Time Machine") { model.setBackup([project], excluded: false) }
                    .controlSize(.small)
            } else {
                Button("Exclude from Time Machine…") {
                    if b.level == .recoverable { model.setBackup([project], excluded: true) } else { confirmingBackupExclusion = true }
                }
                .controlSize(.small)
                .disabled(b.level == .localOnly)
                .help(b.level == .localOnly ? "No remote: Time Machine is its only backup" : "Leave the whole project out of backups; it can be cloned again")
            }
        }
        .confirmationDialog("Exclude \(project.name) from Time Machine?", isPresented: $confirmingBackupExclusion) {
            Button("Exclude anyway", role: .destructive) { model.setBackup([project], excluded: true, force: true) }
        } message: {
            Text("This would no longer be in any backup: \(b.reasons.joined(separator: "; ")).")
        }
    }

    private var depsTitle: String {
        guard let deps = pendingDeps else { return "" }
        return deps.count == 1
            ? "Delete the dependencies of \(deps[0].branch ?? deps[0].name)?"
            : "Delete the dependencies of \(deps.count) worktrees?"
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(project.name).font(.title2.weight(.semibold))
                Spacer()
                Button { reveal(project.path) } label: { Image(systemName: "folder") }
                    .buttonStyle(.borderless).help("Reveal in Finder")
            }
            Text(Paths.tilde(project.path)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            HStack(spacing: 6) {
                ForEach(project.stacks, id: \.self) { Badge(text: $0, color: .blue) }
                if !project.isGit { Badge(text: "no git", color: .secondary) }
            }
            if let b = project.backup { backupRow(b) }
            if let branch = project.currentBranch {
                Label(branch + (project.dirtyFiles > 0 ? " · \(project.dirtyFiles) uncommitted" : ""),
                      systemImage: "arrow.triangle.branch")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Text("\(formatBytes(project.sizeBytes)) on disk · active \(relativeAge(project.lastActivity))")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func group<Content: View>(_ title: String, trailing: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title, trailing: trailing)
            VStack(spacing: 0) { content() }
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func artifactRow(_ a: Artifact) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(String(a.path.dropFirst(project.path.count + 1))).lineLimit(1).truncationMode(.middle)
                Text(a.tool.isEmpty ? a.kind.label : "\(a.kind.label) · \(a.tool)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            SizeText(bytes: a.sizeBytes)
            if model.busy.contains("artifact:\(a.path)") {
                ProgressView().controlSize(.small)
            } else {
                Button { pendingArtifact = a } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("Delete this folder")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
    }

    private func candidate(for w: Worktree) -> Candidate {
        Candidate(
            id: "worktree:\(w.path)", kind: .worktree, confidence: w.verdict == .done ? .safe : .review,
            title: w.branch ?? w.name, detail: w.reason, projectName: project.name, repoPath: project.path,
            path: w.path, branch: w.branch, sizeBytes: w.sizeBytes,
            deleteBranch: w.verdict == .done && w.branch != nil, forceDeleteBranch: w.branchFullyMerged,
            isPrunable: w.verdict == .prunable)
    }

    /// Two lines, so the name keeps the width: name, size and remove; then the state and the dependencies.
    private func worktreeRow(_ w: Worktree) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(w.branch ?? w.name).lineLimit(1).truncationMode(.middle)
                    .help(w.branch ?? w.name)
                Spacer(minLength: 8)
                SizeText(bytes: w.sizeBytes).fixedSize()
                if model.busy.contains("worktree:\(w.path)") {
                    ProgressView().controlSize(.small)
                } else {
                    Button { pendingWorktree = w } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .disabled(!w.verdict.isRemovable)
                        .help(w.verdict.isRemovable ? "Remove this worktree" : "Not removable: \(w.reason)")
                }
            }
            HStack(spacing: 6) {
                Badge(text: w.verdict.label, color: w.verdict.color)
                if w.isAgentWorktree { Badge(text: "agent", color: .purple) }
                Text([w.reason, "active \(relativeAge(w.lastActivity))"].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(w.reason)
                Spacer(minLength: 8)
                if w.verdict != .prunable, w.artifactBytes > 0 {
                    if w.artifacts.contains(where: { model.busy.contains("artifact:\($0.path)") }) {
                        ProgressView().controlSize(.small)
                    } else {
                        Button { pendingDeps = [w] } label: {
                            Label(formatBytes(w.artifactBytes), systemImage: "shippingbox").monospacedDigit()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .fixedSize()
                        .help("Delete its dependency and build folders: \(w.artifacts.map(\.name).joined(separator: ", ")). The worktree stays.")
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .contextMenu {
            Button("Reveal in Finder") { reveal(w.path) }
            if let url = w.pr.flatMap({ URL(string: $0.url) }) {
                Button("Open Pull Request") { NSWorkspace.shared.open(url) }
            }
        }
    }

    private func branchRow(_ b: BranchInfo) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(b.name).lineLimit(1).truncationMode(.middle)
                Text(b.reason).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.busy.contains("branch:\(project.path)#\(b.name)") {
                ProgressView().controlSize(.small)
            } else {
                Button { pendingBranch = b } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("Delete this merged local branch")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
    }
}
