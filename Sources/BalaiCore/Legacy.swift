import Foundation

/// Until 0.3 the app was called "Range ta chambre" and its command `rtc`. This carries an
/// existing install over, once: the app and the CLI both call `migrate()` when they start.
public enum Legacy {
    static let name = "range-ta-chambre"
    static let agentLabel = "app.rangetachambre.autotidy"
    public static let bundleIdentifier = "app.rangetachambre.mac"

    /// Old and new location of the configuration, the journal and the cache.
    static func folders(home: String = Paths.home) -> [(old: String, new: String)] {
        [("\(home)/.config/\(name)", "\(home)/.config/balai"),
         ("\(home)/Library/Logs/\(name)", "\(home)/Library/Logs/balai"),
         ("\(home)/Library/Caches/\(name)", "\(home)/Library/Caches/balai")]
    }

    /// Moves what the old folders hold to the new ones. Never overwrites: a file that already
    /// exists under the new name wins and the old one stays where it is.
    static func moveFolders(home: String = Paths.home) {
        let fm = FileManager.default
        for (old, new) in folders(home: home) where Paths.isRealDirectory(old) {
            try? fm.createDirectory(atPath: new, withIntermediateDirectories: true)
            for item in (try? fm.contentsOfDirectory(atPath: old)) ?? [] where !fm.fileExists(atPath: "\(new)/\(item)") {
                try? fm.moveItem(atPath: "\(old)/\(item)", toPath: "\(new)/\(item)")
            }
            if ((try? fm.contentsOfDirectory(atPath: old)) ?? ["?"]).isEmpty { try? fm.removeItem(atPath: old) }
        }
    }

    public static func migrate() {
        moveFolders()
        // The daily job installed from Tips ran `rtc auto` under the old label: replace it.
        let fm = FileManager.default
        let oldAgent = "\(Paths.home)/Library/LaunchAgents/\(agentLabel).plist"
        guard fm.fileExists(atPath: oldAgent) else { return }
        _ = Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(agentLabel)"], timeout: 10)
        try? fm.removeItem(atPath: oldAgent)
        if !fm.fileExists(atPath: AutoTidy.agentPath) { _ = try? Optimizations.apply("auto-tidy-agent", scan: nil) }
    }
}
