import AppKit
import BalaiCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Debug: `--appearance light|dark` forces the app's appearance (for screenshots).
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--appearance"), i + 1 < args.count {
            NSApp.appearance = NSAppearance(named: args[i + 1] == "dark" ? .darkAqua : .aqua)
        }
        // Debug: `--window-size 900x560` resizes the main window (layout checks at a given size).
        if let i = args.firstIndex(of: "--window-size"), i + 1 < args.count {
            let parts = args[i + 1].split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    guard let window = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) }) else { return }
                    window.setFrame(NSRect(x: 80, y: 80, width: parts[0], height: parts[1]), display: true)
                }
            }
        }
        // Needed when the binary is run outside an .app bundle (swift run).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct Main: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()
    @StateObject private var updates = Updates()
    @AppStorage("showMenuBarExtra") private var showMenuBarExtra = true

    var body: some Scene {
        Window("Balai", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 560)
                .onAppear {
                    let model = self.model
                    updates.isBusy = { !model.busy.isEmpty || model.autoTidyRunning }
                    model.startIfNeeded()
                }
        }
        .defaultSize(width: 1080, height: 700)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updates: updates)
            }
            CommandGroup(after: .newItem) {
                Button("Rescan") { model.rescan() }.keyboardShortcut("r")
            }
            CommandGroup(before: .toolbar) {
                ForEach(Array(SidebarItem.allCases.enumerated()), id: \.element) { index, item in
                    Button(item.title) { model.section = item }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                }
                Divider()
            }
        }

        Settings {
            SettingsView(updates: updates).environmentObject(model)
        }

        MenuBarExtra(isInserted: $showMenuBarExtra) {
            MenuBarContent().environmentObject(model)
        } label: {
            MenuBarGlyph()
        }
    }
}

/// The broom, drawn as a template image so the menu bar tints it. Falls back to a symbol when the
/// bundled glyph is missing (`swift run`).
struct MenuBarGlyph: View {
    private static let glyph: NSImage? = {
        guard let url = Bundle.main.url(forResource: "balai-glyph", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }()

    var body: some View {
        if let glyph = Self.glyph { Image(nsImage: glyph) } else { Image(systemName: "sparkles") }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("\(formatBytes(model.stats.diskFree)) free on disk")
        Text(model.finished.isEmpty
             ? "C'est propre."
             : "\(model.finished.count) things to tidy up (\(formatBytes(model.safeBytes)) safe)")
        if let scan = model.scan {
            Text("Scanned \(relativeAge(scan.date))")
        }
        if model.tally.totalBytes > 0 {
            Text("\(formatBytes(model.tally.totalBytes)) tidied so far")
        }
        Divider()
        Button("Open Balai") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button(model.isScanning ? "Scanning…" : "Rescan") { model.rescan() }.disabled(model.isScanning)
        Divider()
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    /// The sections as a non-optional binding for the toolbar's segmented control.
    private var selection: Binding<SidebarItem> {
        Binding(get: { model.section ?? .overview }, set: { model.section = $0 })
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Group {
                    switch model.section ?? .overview {
                    case .overview: OverviewView()
                    case .tidy: TidyView()
                    case .projects: ProjectsView()
                    case .caches: CachesView()
                    case .agents: AgentsView()
                    case .tips: TipsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top) {
                    if let notice = model.notice { NoticeBanner(notice: notice) }
                }
                Divider()
                StatusBar()
            }
            .navigationTitle("Balai")
            .hidingToolbarTitle()
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Section", selection: selection) {
                        ForEach(SidebarItem.allCases) { item in
                            // The native segmented control shows titles only (it drops SF Symbol images).
                            Text(segmentTitle(item)).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { model.rescan() } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                        .disabled(model.isScanning)
                        .help("Scan projects, worktrees and build folders again")
                }
            }
        }
    }

    private func segmentTitle(_ item: SidebarItem) -> String {
        let count = model.finished.count
        return item == .tidy && count > 0 ? "\(item.shortTitle) \(count)" : item.shortTitle
    }
}

extension View {
    /// The section picker needs the toolbar's width; the window keeps its title in the Window menu.
    @ViewBuilder func hidingToolbarTitle() -> some View {
        if #available(macOS 15.0, *) { toolbar(removing: .title) } else { self }
    }
}

/// Scan state, visible on every section: progress while scanning, otherwise the last scan.
struct StatusBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            if model.isScanning {
                ProgressView().controlSize(.small).progressViewStyle(.linear).frame(width: 120)
                Text(model.progress).lineLimit(1).truncationMode(.middle)
            } else if let scan = model.scan {
                Text("\(scan.projects.count) projects · scanned \(relativeAge(scan.date)) in \(Int(scan.duration)) s")
            } else {
                Text("Not scanned yet")
            }
            Spacer()
            if model.autoTidyRunning {
                ProgressView().controlSize(.small)
                Text("Tidying automatically…")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(.bar)
    }
}

struct NoticeBanner: View {
    @EnvironmentObject var model: AppModel
    let notice: Notice

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(notice.isError ? .orange : .green)
            VStack(alignment: .leading, spacing: 3) {
                Text(notice.title).fontWeight(.medium)
                ForEach(notice.details.prefix(6), id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if notice.details.count > 6 {
                    Text("and \(notice.details.count - 6) more").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button { model.notice = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .task(id: notice.id) {
            guard !notice.isError else { return }
            try? await Task.sleep(for: .seconds(6))
            if model.notice?.id == notice.id { model.notice = nil }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var updates: Updates
    @EnvironmentObject var model: AppModel
    @AppStorage("showMenuBarExtra") private var showMenuBarExtra = true

    var body: some View {
        Form {
            Section("Folders to scan") {
                ForEach(model.config.roots, id: \.self) { root in
                    HStack {
                        Image(systemName: "folder")
                        Text(root)
                        Spacer()
                        Button { model.config.roots.removeAll { $0 == root } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                Button("Add folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = true
                    guard panel.runModal() == .OK else { return }
                    for url in panel.urls {
                        let path = Paths.tilde(url.path)
                        if !model.config.roots.contains(path) { model.config.roots.append(path) }
                    }
                }
            }
            Section("What counts as done") {
                Stepper("Stale after \(model.config.staleDays) days without activity",
                        value: $model.config.staleDays, in: 3...365)
                Toggle("Ask GitHub for pull request state (uses `gh`)", isOn: $model.config.useGitHub)
                Text("Squash-merged pull requests are invisible to git alone. With this on, each scan runs `gh pr list` in repositories hosted on GitHub.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Limits reported to coding agents") {
                Stepper("Warn below \(model.config.minFreeDiskGB) GB of free disk",
                        value: $model.config.minFreeDiskGB, in: 1...500)
                Stepper("Warn above \(model.config.maxAgentSessions) agent sessions",
                        value: $model.config.maxAgentSessions, in: 1...50)
                Stepper("Warn above a load of \(model.config.maxLoadPerCore, specifier: "%.1f") per core",
                        value: $model.config.maxLoadPerCore, in: 0.5...8, step: 0.1)
            }
            Section("Keep it tidy automatically") {
                Toggle("Tidy the obvious things on my own", isOn: $model.config.autoTidy)
                    .onChange(of: model.config.autoTidy) { _, on in if on { model.requestNotificationPermission() } }
                Stepper("Every \(model.config.autoTidyIntervalHours) hours while the app runs",
                        value: $model.config.autoTidyIntervalHours, in: 1...168)
                Toggle("Build and dependency folders of idle projects", isOn: $model.config.autoTidyArtifacts)
                Toggle("Finished worktrees and branches", isOn: $model.config.autoTidyWorktrees)
                Toggle("Docker leftovers", isOn: $model.config.autoTidyDocker)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(AutoTidy.rules.enumerated()), id: \.offset) { _, rule in
                        Label(rule.text, systemImage: rule.take ? "checkmark.circle" : "xmark.circle")
                            .foregroundStyle(rule.take ? Color.secondary : Color.secondary.opacity(0.8))
                            .font(.caption)
                    }
                    Text("Every git action is journaled; deleted branches can be restored from “À ranger” or with `balai undo`.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Preview now") { model.previewAutoTidy() }
                    if model.autoTidyRunning { ProgressView().controlSize(.small) }
                    Spacer()
                    if let run = model.lastAutoRun {
                        Text("Last run \(relativeAge(run.date)): \(formatBytes(run.bytes ?? 0))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let plan = model.autoTidyPreview {
                    if plan.isEmpty {
                        Text("Nothing obvious to tidy right now.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Would take \(plan.count) item\(plan.count == 1 ? "" : "s"), \(formatBytes(plan.reduce(0) { $0 + $1.sizeBytes })) (plus Docker leftovers):")
                            .font(.caption)
                        ForEach(plan.prefix(12)) { c in
                            HStack {
                                Text(c.kind == .artifact ? c.title : "\(c.projectName) · \(c.kind.rawValue) \(c.title)")
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer()
                                SizeText(bytes: c.sizeBytes)
                            }
                            .font(.caption)
                        }
                        if plan.count > 12 { Text("and \(plan.count - 12) more").font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            Section("Updates") {
                Toggle("Check for updates automatically (daily)", isOn: Binding(
                    get: { updates.automaticallyChecks }, set: { updates.automaticallyChecks = $0 }))
                    .disabled(!updates.isEnabled)
                HStack {
                    Text("Version \(Updates.version)").foregroundStyle(.secondary)
                    Spacer()
                    CheckForUpdatesButton(updates: updates)
                }
                if let reason = updates.disabledReason {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Updates are verified with the release's EdDSA signature. An update waits until any clean or automatic tidy pass is over.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle("Show in the menu bar", isOn: $showMenuBarExtra)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 680)
    }
}
