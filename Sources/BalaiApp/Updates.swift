import AppKit
import Combine
import Sparkle
import SwiftUI

/// Sparkle 2 auto-updates. Authenticity comes from Sparkle's EdDSA signature on each
/// release (the app itself is only ad-hoc signed), so the updater only starts when the
/// bundle carries a public key (`SUPublicEDKey`) and a feed.
@MainActor
final class Updates: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheck = false
    /// Why updates are unavailable, nil when they work.
    let disabledReason: String?
    /// Busy means a clean or an automatic tidy pass is running: installing then would
    /// quit the app halfway through.
    var isBusy: () -> Bool = { false }

    private var controller: SPUStandardUpdaterController?
    private var cancellables = Set<AnyCancellable>()

    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    override init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let key = (info["SUPublicEDKey"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        if AppModel.isDemo {
            disabledReason = "Updates are off in demo mode."
        } else if Bundle.main.bundleIdentifier == nil || Bundle.main.bundleURL.pathExtension != "app" {
            disabledReason = "Updates only work in the app bundle (scripts/bundle.sh)."
        } else if key.isEmpty {
            disabledReason = "This build has no update signing key (sparkle-public-key.txt), so updates are off."
        } else if info["SUFeedURL"] == nil {
            disabledReason = "This build has no update feed."
        } else {
            disabledReason = nil
        }
        super.init()
        guard disabledReason == nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.canCheck = $0 }
            .store(in: &cancellables)
    }

    var isEnabled: Bool { controller != nil }

    func checkForUpdates() { controller?.checkForUpdates(nil) }

    var automaticallyChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            objectWillChange.send()
            controller?.updater.automaticallyChecksForUpdates = newValue
        }
    }

    // MARK: SPUUpdaterDelegate

    /// Never relaunch into an update while files are being deleted: wait for the pass to end.
    nonisolated func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                             untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        MainActor.assumeIsolated {
            guard isBusy() else { return false }
            Task { @MainActor [weak self] in
                while let self, self.isBusy() { try? await Task.sleep(for: .seconds(2)) }
                installHandler()
            }
            return true
        }
    }
}

/// "Check for Updates…" in the app menu; greyed out with the reason when unavailable.
struct CheckForUpdatesButton: View {
    @ObservedObject var updates: Updates

    var body: some View {
        Button(updates.isEnabled ? "Check for Updates…" : "Check for Updates… (unavailable)") { updates.checkForUpdates() }
            .disabled(!updates.canCheck)
            .help(updates.disabledReason ?? "Look for a newer version now")
    }
}
