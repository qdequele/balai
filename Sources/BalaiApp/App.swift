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
        if Snapshot.requestedSize != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                guard let window = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) }) else { return }
                Snapshot.resize(window)
            }
        }
        // Debug: `--snapshot file.png` saves the main window at the screen's full resolution, then quits.
        // The app draws its own window, so this needs no Screen Recording permission.
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            Snapshot.save(to: args[i + 1])
        }
        // Needed when the binary is run outside an .app bundle (swift run).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

enum Snapshot {
    /// `--window-size 1280x720`, if given.
    static var requestedSize: CGSize? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--window-size"), i + 1 < args.count else { return nil }
        let parts = args[i + 1].split(separator: "x").compactMap { Double($0) }
        return parts.count == 2 ? CGSize(width: parts[0], height: parts[1]) : nil
    }

    static func resize(_ window: NSWindow) {
        guard let size = requestedSize, window.frame.size != size else { return }
        window.setFrame(NSRect(x: 80, y: 80, width: size.width, height: size.height), display: true)
    }

    /// Waits for the main window and for the layout to settle, then writes it as a PNG, title bar included.
    static func save(to path: String, attempts: Int = 40) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) }),
                  let frame = window.contentView?.superview else {
                if attempts > 0 { save(to: path, attempts: attempts - 1) } else { NSApp.terminate(nil) }
                return
            }
            resize(window)  // the window may have opened after the launch-time resize
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
                frame.cacheDisplay(in: frame.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                NSApp.terminate(nil)
            }
        }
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
            Image(systemName: "bed.double.fill")
        }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("\(formatBytes(model.stats.diskFree)) free on disk")
        Text(model.finished.isEmpty
             ? "C'est propre."
             : "\(model.finished.count) \(model.finished.count == 1 ? "thing" : "things") to tidy up (\(formatBytes(model.safeBytes)) safe)")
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

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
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
            .background(Style.page)
            .safeAreaInset(edge: .top) {
                if let notice = model.notice { NoticeBanner(notice: notice) }
            }
            .navigationTitle("Balai")
            .hidingToolbarTitle()
        }
    }
}

extension View {
    /// The window keeps its title in the Window menu; the page titles say where you are.
    @ViewBuilder func hidingToolbarTitle() -> some View {
        if #available(macOS 15.0, *) { toolbar(removing: .title) } else { self }
    }
}

/// The sections, then this Mac and the state of the last scan at the bottom. Plain rows with a light
/// grey selection rather than the accent-coloured one of a sidebar list.
struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach([SidebarItem.overview, .tidy, .projects]) { row($0) }
            Text("This Mac").font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 4)
            ForEach([SidebarItem.caches, .agents, .tips]) { row($0) }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .safeAreaInset(edge: .bottom, spacing: 0) { MachineFooter() }
    }

    private func row(_ item: SidebarItem) -> some View {
        let selected = (model.section ?? .overview) == item
        return Button { model.section = item } label: {
            HStack(spacing: 10) {
                Image(systemName: item.icon).frame(width: 20).foregroundStyle(selected ? .primary : .secondary)
                Text(item.title)
                Spacer()
                if item == .tidy, !model.finished.isEmpty {
                    Text("\(model.finished.count)").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(selected ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// This Mac: free disk, and the last scan (or its progress), with Rescan and Settings at hand.
struct MachineFooter: View {
    @EnvironmentObject var model: AppModel

    private var scanLine: String {
        if model.isScanning { return model.progress }
        if model.autoTidyRunning { return "Tidying automatically…" }
        guard let scan = model.scan else { return "Not scanned yet" }
        return "\(scan.projects.count) projects · scanned \(relativeAge(scan.date))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Button { model.rescan() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Rescan").disabled(model.isScanning)
                SettingsLink { Image(systemName: "gearshape") }.help("Settings")
                Spacer()
                if model.isScanning || model.autoTidyRunning { ProgressView().controlSize(.small) }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            Divider()
            HStack(spacing: 10) {
                IconTile(symbol: "laptopcomputer", tint: .primary, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(formatBytes(model.stats.diskFree)) free").font(.callout.weight(.medium)).monospacedDigit()
                    Text(scanLine).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .help(model.scan.map { "Last scan took \(Int($0.duration)) s" } ?? "")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .padding(.top, 8)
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
                    Text("Every git action is journaled; deleted branches can be restored from Tidy or with `balai undo`.")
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
