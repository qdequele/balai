import Foundation

/// A machine-wide cache: package manager stores, build caches, container images.
public struct CacheEntry: Codable, Identifiable, Hashable {
    public enum Safety: String, Codable {
        /// Re-downloaded or rebuilt on demand.
        case safe
        /// Regenerable, but slow or expensive to get back.
        case careful
        /// Shown for information; clean it with its own tool.
        case info
    }
    public var id: String
    public var name: String
    public var category: String
    public var detail: String
    public var safety: Safety
    public var paths: [String] = []
    /// Preferred way to clean; falls back to emptying `paths`.
    public var command: [String]?
    public var sizeBytes: Int64 = 0
    public var canClean: Bool { safety != .info }
    public var commandLine: String? { command?.joined(separator: " ") }
}

public enum Caches {
    static func definitions() -> [CacheEntry] {
        let h = Paths.home
        let lib = "\(h)/Library"
        func e(_ id: String, _ name: String, _ category: String, _ detail: String, _ safety: CacheEntry.Safety,
               _ paths: [String], _ command: [String]? = nil) -> CacheEntry {
            CacheEntry(id: id, name: name, category: category, detail: detail, safety: safety, paths: paths, command: command)
        }
        var pnpmStore = "\(lib)/pnpm/store"
        if Shell.which("pnpm") != nil {
            let r = Shell.run("pnpm", ["store", "path"], timeout: 8)
            if r.ok, r.trimmed.hasPrefix("/") { pnpmStore = r.trimmed }
        }
        var list = baseDefinitions(h: h, lib: lib, pnpmStore: pnpmStore)
        if let target = cargoTargetDir() {
            let tilde = Paths.tilde(target)
            let profiles = ((try? FileManager.default.contentsOfDirectory(atPath: target)) ?? [])
                .map { "\(target)/\($0)/incremental" }
                .filter { Paths.isRealDirectory($0) }
            if let i = list.firstIndex(where: { $0.id == "sccache" }) {
                list.insert(e("cargo-target-incremental", "Cargo target: incremental", "Rust",
                              "Incremental-compilation state in the shared target dir (\(tilde)). Only speeds up rebuilds of crates you are editing.",
                              .safe, profiles), at: i)
                list.insert(e("cargo-target", "Cargo target dir (shared)", "Rust",
                              "Every build artifact of every project and worktree (\(tilde)), never garbage-collected. The next build of each project starts from scratch.",
                              .careful, [target]), at: i + 1)
            }
        }
        return list
    }

    /// The shared Cargo target directory, from `CARGO_TARGET_DIR` or `build.target-dir` in
    /// `~/.cargo/config.toml`. Nil when each project keeps its own `target/`.
    static func cargoTargetDir() -> String? {
        let env = ProcessInfo.processInfo.environment["CARGO_TARGET_DIR"] ?? ""
        let config = (try? String(contentsOfFile: "\(Paths.home)/.cargo/config.toml", encoding: .utf8)) ?? ""
        return resolveCargoTargetDir(env: env, config: config)
    }

    static func resolveCargoTargetDir(env: String, config: String) -> String? {
        var raw = env.isEmpty ? (TomlLite.value(section: "build", key: "target-dir", in: config) ?? "") : env
        if raw.hasPrefix("~/") { raw = Paths.home + raw.dropFirst(1) }
        guard raw.hasPrefix("/"), raw != "/", raw != Paths.home, Paths.isRealDirectory(raw) else { return nil }
        return raw
    }

    private static func baseDefinitions(h: String, lib: String, pnpmStore: String) -> [CacheEntry] {
        func e(_ id: String, _ name: String, _ category: String, _ detail: String, _ safety: CacheEntry.Safety,
               _ paths: [String], _ command: [String]? = nil) -> CacheEntry {
            CacheEntry(id: id, name: name, category: category, detail: detail, safety: safety, paths: paths, command: command)
        }
        return [
            // JavaScript
            e("npm", "npm cache", "JavaScript", "Downloaded tarballs. Re-fetched on the next install.", .safe,
              ["\(h)/.npm/_cacache"], ["npm", "cache", "clean", "--force"]),
            e("npx", "npx cache", "JavaScript", "Packages run once with npx.", .safe, ["\(h)/.npm/_npx"]),
            e("pnpm", "pnpm store", "JavaScript", "Content-addressed store. Prune only drops packages no project links to.", .safe,
              [pnpmStore], ["pnpm", "store", "prune"]),
            e("yarn", "Yarn cache", "JavaScript", "Yarn classic and berry global caches.", .safe,
              ["\(lib)/Caches/Yarn", "\(h)/.yarn/berry/cache"]),
            e("bun", "Bun cache", "JavaScript", "Bun install cache.", .safe, ["\(h)/.bun/install/cache"]),
            e("deno", "Deno cache", "JavaScript", "Remote modules and compiled output.", .safe, ["\(lib)/Caches/deno"]),
            e("turbo", "Turborepo cache", "JavaScript", "Global task cache.", .safe, ["\(lib)/Caches/turborepo"]),
            // Browsers for tests
            e("playwright", "Playwright browsers", "Test browsers", "Bundled Chromium/Firefox/WebKit builds. Old versions pile up.", .careful,
              ["\(lib)/Caches/ms-playwright"]),
            e("puppeteer", "Puppeteer browsers", "Test browsers", "Downloaded Chrome builds.", .careful, ["\(h)/.cache/puppeteer"]),
            e("cypress", "Cypress binaries", "Test browsers", "Cypress app binaries.", .careful, ["\(lib)/Caches/Cypress"]),
            // Rust
            e("cargo-registry", "Cargo registry", "Rust", "Downloaded crates and extracted sources.", .safe,
              ["\(h)/.cargo/registry/cache", "\(h)/.cargo/registry/src"]),
            e("cargo-git", "Cargo git checkouts", "Rust", "Git dependencies.", .safe, ["\(h)/.cargo/git/checkouts", "\(h)/.cargo/git/db"]),
            e("sccache", "sccache", "Rust", "Shared compilation cache.", .safe, ["\(lib)/Caches/Mozilla.sccache"]),
            e("rustup", "Rust toolchains", "Rust", "Installed toolchains. Remove old ones with `rustup toolchain uninstall`.", .info,
              ["\(h)/.rustup/toolchains"]),
            // Python
            e("pip", "pip cache", "Python", "Wheels and HTTP cache.", .safe, ["\(lib)/Caches/pip"], ["pip3", "cache", "purge"]),
            e("uv", "uv cache", "Python", "uv wheels, builds and Python downloads.", .safe, ["\(h)/.cache/uv"], ["uv", "cache", "clean"]),
            e("poetry", "Poetry cache", "Python", "Poetry artifacts and virtualenvs.", .careful, ["\(lib)/Caches/pypoetry"]),
            e("pre-commit", "pre-commit hooks", "Python", "Cached hook environments.", .safe, ["\(h)/.cache/pre-commit"]),
            // Go / JVM
            e("go-mod", "Go module cache", "Go", "Downloaded modules.", .safe, ["\(h)/go/pkg/mod"], ["go", "clean", "-modcache"]),
            e("go-build", "Go build cache", "Go", "Compiled packages.", .safe, ["\(lib)/Caches/go-build"], ["go", "clean", "-cache"]),
            e("gradle", "Gradle caches", "JVM", "Dependencies and build cache.", .safe, ["\(h)/.gradle/caches"]),
            e("maven", "Maven repository", "JVM", "Downloaded dependencies.", .careful, ["\(h)/.m2/repository"]),
            // Apple
            e("derived-data", "Xcode DerivedData", "Apple", "Build products and indexes for every Xcode project.", .safe,
              ["\(lib)/Developer/Xcode/DerivedData"]),
            e("xcode-archives", "Xcode Archives", "Apple", "Past app archives, including their dSYMs.", .info,
              ["\(lib)/Developer/Xcode/Archives"]),
            e("device-support", "iOS DeviceSupport", "Apple", "Symbols for every iOS version ever plugged in.", .safe,
              ["\(lib)/Developer/Xcode/iOS DeviceSupport"]),
            e("simulators", "Simulator devices", "Apple", "Simulator data. The command only removes unavailable runtimes' devices.", .careful,
              ["\(lib)/Developer/CoreSimulator/Devices"], ["xcrun", "simctl", "delete", "unavailable"]),
            e("cocoapods", "CocoaPods cache", "Apple", "Downloaded pods.", .safe, ["\(lib)/Caches/CocoaPods"]),
            e("swiftpm", "SwiftPM cache", "Apple", "Package repositories and artifacts.", .safe,
              ["\(lib)/Caches/org.swift.swiftpm"]),
            // System tools
            e("homebrew", "Homebrew downloads", "Tools", "Bottles and old versions.", .safe,
              ["\(lib)/Caches/Homebrew"], ["brew", "cleanup", "-s", "--prune=all"]),
            // AI
            e("huggingface", "Hugging Face hub", "AI", "Downloaded models and datasets.", .careful, ["\(h)/.cache/huggingface"]),
            e("ollama", "Ollama models", "AI", "Local models. Remove one with `ollama rm`.", .info, ["\(h)/.ollama/models"]),
            // Coding agents
            e("claude-history", "Claude Code sessions", "Coding agents",
              "Transcripts and memory per project. Shorten retention with `cleanupPeriodDays` (see Optimizations).", .info,
              ["\(h)/.claude/projects"]),
            e("claude-file-history", "Claude Code file checkpoints", "Coding agents",
              "Backups used by /rewind. Expire with `cleanupPeriodDays`.", .info, ["\(h)/.claude/file-history"]),
            e("claude-scratch", "Claude Code debug logs and snapshots", "Coding agents",
              "Debug logs, shell snapshots and pasted content cache.", .safe,
              ["\(h)/.claude/debug", "\(h)/.claude/shell-snapshots", "\(h)/.claude/paste-cache"]),
            e("codex-sessions", "Codex sessions", "Coding agents", "Session rollouts and logs.", .info,
              ["\(h)/.codex/sessions", "\(h)/.codex/log"]),
            e("cursor-cache", "Cursor caches", "Coding agents", "Editor HTTP and code caches.", .safe,
              ["\(lib)/Application Support/Cursor/Cache", "\(lib)/Application Support/Cursor/CachedData",
               "\(lib)/Application Support/Cursor/Code Cache"]),
            e("vscode-cache", "VS Code caches", "Coding agents", "Editor HTTP and code caches.", .safe,
              ["\(lib)/Application Support/Code/Cache", "\(lib)/Application Support/Code/CachedData",
               "\(lib)/Application Support/Code/Code Cache", "\(lib)/Application Support/Code/CachedExtensionVSIXs"]),
        ]
    }

    static func parseDockerSize(_ text: String) -> Int64 {
        let token = text.split(separator: " ").first.map(String.init) ?? text
        let units: [(String, Double)] = [("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("KB", 1e3), ("B", 1)]
        for (suffix, factor) in units where token.hasSuffix(suffix) {
            return Int64((Double(token.dropLast(suffix.count)) ?? 0) * factor)
        }
        return 0
    }

    static func dockerEntries() -> [CacheEntry] {
        guard Shell.which("docker") != nil else { return [] }
        let r = Shell.run("docker", ["system", "df", "--format", "{{json .}}"], timeout: 8)
        guard r.ok else { return [] }
        var entries: [CacheEntry] = []
        for line in r.lines {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = obj["Type"] as? String else { continue }
            let reclaimable = parseDockerSize(obj["Reclaimable"] as? String ?? "")
            let total = obj["Size"] as? String ?? "?"
            let count = obj["TotalCount"].map { "\($0)" } ?? "?"
            var entry: CacheEntry
            switch type {
            case "Images":
                entry = CacheEntry(id: "docker-images", name: "Docker images", category: "Containers",
                    detail: "\(count) images, \(total) in total. Cleaning removes every image no container uses, current ones included: they have to be pulled or rebuilt again.",
                    safety: .careful, command: ["docker", "image", "rm", "<every image no container uses>"])
            case "Build Cache":
                entry = CacheEntry(id: "docker-build", name: "Docker build cache", category: "Containers",
                    detail: "\(total) of layer cache. The next builds start cold.",
                    safety: .safe, command: ["docker", "builder", "prune", "-f"])
            case "Containers":
                entry = CacheEntry(id: "docker-containers", name: "Stopped containers", category: "Containers",
                    detail: "\(count) containers, \(total) in total. Cleaning removes the stopped ones.",
                    safety: .careful, command: ["docker", "container", "prune", "-f"])
            case "Local Volumes":
                entry = CacheEntry(id: "docker-volumes", name: "Docker volumes", category: "Containers",
                    detail: "\(count) volumes, \(total). They hold data (databases!), so prune them yourself with `docker volume prune`.",
                    safety: .info)
            default: continue
            }
            entry.sizeBytes = reclaimable
            entries.append(entry)
        }
        return entries
    }

    // MARK: Older Docker builds

    struct DockerImage: Equatable {
        var id: String
        /// `repo:tag` references; empty for a dangling image.
        var refs: [String]
        var created: Date
        /// `com.docker.compose.service` label, set on images Compose builds.
        var service: String?
        var layers: [String]
        /// Containers (any state) using the image.
        var containers: Int
        var uniqueSize: Int64
        /// Full size, shared layers included (what `docker image ls` shows).
        var size: Int64 = 0

        /// Builds of the same Compose service from the same Dockerfile (different worktrees
        /// get different project names) share the service name and their base layers.
        var buildKey: String? {
            guard let service, !layers.isEmpty else { return nil }
            return "\(service)|\(layers.count)|" + layers.prefix(max(1, layers.count / 2)).joined(separator: ",")
        }
    }

    /// Images superseded by a newer build: every Compose build but the newest of its group,
    /// and dangling images left by rebuilds. Images used by a container are always kept,
    /// and pulled tagged images (`postgres:16`) are never considered.
    static func supersededBuilds(_ images: [DockerImage]) -> [DockerImage] {
        var newest: [String: Date] = [:]
        for image in images where !image.refs.isEmpty {
            if let key = image.buildKey { newest[key] = max(newest[key] ?? image.created, image.created) }
        }
        return images.filter { image in
            guard image.containers == 0 else { return false }
            if image.refs.isEmpty { return true }
            guard let key = image.buildKey, let latest = newest[key] else { return false }
            return image.created < latest
        }.sorted { $0.uniqueSize > $1.uniqueSize }
    }

    static func parseDockerDate(_ text: String) -> Date? {
        let trimmed = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: trimmed)
    }

    /// Read-only: lists local images with what `supersededBuilds` needs.
    static func dockerImages() -> [DockerImage]? {
        guard Shell.which("docker") != nil else { return nil }
        let df = Shell.run("docker", ["system", "df", "-v", "--format", "{{json .}}"], timeout: 30)
        guard df.ok, let root = try? JSONSerialization.jsonObject(with: Data(df.stdout.utf8)) as? [String: Any],
              let rows = root["Images"] as? [[String: Any]] else { return nil }
        var byID: [String: DockerImage] = [:]
        for row in rows {
            guard let id = row["ID"] as? String else { continue }
            let repo = row["Repository"] as? String ?? "<none>", tag = row["Tag"] as? String ?? "<none>"
            var image = byID[id] ?? DockerImage(
                id: id, refs: [], created: .distantPast, service: nil, layers: [],
                containers: Int("\(row["Containers"] ?? "0")") ?? 1,
                uniqueSize: parseDockerSize(row["UniqueSize"] as? String ?? ""),
                size: parseDockerSize(row["Size"] as? String ?? ""))
            if repo != "<none>", tag != "<none>" { image.refs.append("\(repo):\(tag)") }
            byID[id] = image
        }
        guard !byID.isEmpty else { return [] }
        // Plain JSON: a format template fails on images whose config has no Labels key.
        let inspect = Shell.run("docker", ["image", "inspect"] + Array(byID.keys), timeout: 30)
        guard inspect.ok, let list = try? JSONSerialization.jsonObject(with: Data(inspect.stdout.utf8)) as? [[String: Any]] else {
            return nil
        }
        for item in list {
            guard let id = item["Id"] as? String, var image = byID[id] else { continue }
            image.created = parseDockerDate(item["Created"] as? String ?? "") ?? .distantPast
            let labels = (item["Config"] as? [String: Any])?["Labels"] as? [String: String]
            image.service = labels?["com.docker.compose.service"]
            image.layers = ((item["RootFS"] as? [String: Any])?["Layers"] as? [String]) ?? []
            byID[id] = image
        }
        return Array(byID.values)
    }

    static func references(_ images: [DockerImage]) -> [String] {
        images.flatMap { $0.refs.isEmpty ? [$0.id] : $0.refs }
    }

    /// Cache entries that delete images: two confirmations, and an exact list first.
    public static let imageEntryIDs: Set<String> = ["docker-images", "docker-old-builds"]

    /// One image as shown before removal.
    public struct ImageRemoval: Codable, Identifiable, Hashable {
        public var id: String
        /// `repo:tag` (all tags of the image), or "untagged" and the short id.
        public var name: String
        public var sizeBytes: Int64
        /// Space only this image holds (shared layers excluded).
        public var uniqueBytes: Int64
        public var created: Date
    }

    /// Which images an entry would remove right now. Read-only; nil when Docker cannot be
    /// queried, in which case nothing must be offered for deletion.
    /// - `docker-images`: every image no container (running or stopped) uses, tagged or not;
    /// - `docker-old-builds`: images superseded by a newer build of the same Compose service, and untagged leftovers.
    public static func imagesToRemove(_ entryID: String) -> [ImageRemoval]? {
        guard let images = dockerImages(), let chosen = selectImages(entryID, from: images) else { return nil }
        return chosen.map { image in
            ImageRemoval(id: image.id,
                         name: image.refs.isEmpty ? "untagged \(image.id.dropFirst("sha256:".count).prefix(12))" : image.refs.joined(separator: ", "),
                         sizeBytes: image.size, uniqueBytes: image.uniqueSize, created: image.created)
        }.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    static func selectImages(_ entryID: String, from images: [DockerImage]) -> [DockerImage]? {
        switch entryID {
        case "docker-images": return images.filter { $0.containers == 0 }
        case "docker-old-builds": return supersededBuilds(images)
        default: return nil
        }
    }

    /// Removes exactly the confirmed images that still qualify now (no `--force`: Docker
    /// refuses an image a container uses). Journaled.
    public static func removeImages(_ confirmed: [ImageRemoval], entryID: String) -> CleanOutcome {
        guard let current = imagesToRemove(entryID), let images = dockerImages() else {
            return CleanOutcome(id: entryID, ok: false, freedBytes: 0, message: "docker could not be queried; nothing removed")
        }
        let stillEligible = Set(current.map(\.id))
        let targets = images.filter { image in stillEligible.contains(image.id) && confirmed.contains { $0.id == image.id } }
        guard !targets.isEmpty else {
            return CleanOutcome(id: entryID, ok: true, freedBytes: 0, message: "nothing left to remove")
        }
        var entry = JournalEntry(id: UUID().uuidString, date: Date(), kind: .docker, repo: "", branch: nil, tip: nil,
                                 worktreePath: nil, result: "started", note: "\(entryID): " + references(targets).joined(separator: " "))
        Journal.append(entry)
        let r = Shell.run("docker", ["image", "rm"] + references(targets), timeout: 600)
        let remaining = Set((dockerImages() ?? images).map(\.id))
        let removed = targets.filter { !remaining.contains($0.id) }
        let freed = removed.reduce(Int64(0)) { $0 + $1.uniqueSize }
        let failed = targets.count - removed.count
        entry.date = Date(); entry.bytes = freed
        entry.result = failed == 0 ? "ok" : "failed: kept \(failed)"
        Journal.append(entry)
        return Tally.counting(CleanOutcome(
            id: entryID, ok: failed == 0, freedBytes: freed,
            message: failed == 0 ? "removed \(removed.count) image\(removed.count == 1 ? "" : "s")"
                : "removed \(removed.count), kept \(failed): " + r.stderr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)))
    }

    static func oldBuildsEntry() -> CacheEntry? {
        guard let images = dockerImages() else { return nil }
        let old = supersededBuilds(images)
        guard !old.isEmpty else { return nil }
        let dangling = old.filter { $0.refs.isEmpty }.count
        var entry = CacheEntry(
            id: "docker-old-builds", name: "Older Docker builds", category: "Containers",
            detail: "\(old.count - dangling) images superseded by a newer build of the same Compose service, \(dangling) untagged leftovers of rebuilds. The newest build of each service and every image a container uses are kept; pulled images are left alone.",
            safety: .careful, command: ["docker", "image", "rm", "<\(old.count) older builds>"])
        entry.sizeBytes = old.reduce(0) { $0 + $1.uniqueSize }
        return entry
    }

    /// Measures every known cache that exists on this machine.
    public static func scan() -> [CacheEntry] {
        let defs = definitions().compactMap { entry -> CacheEntry? in
            var entry = entry
            entry.paths = entry.paths.filter { FileManager.default.fileExists(atPath: $0) }
            return entry.paths.isEmpty ? nil : entry
        }
        var measured = parallelMap(defs, concurrency: 6) { entry -> CacheEntry in
            var entry = entry
            entry.sizeBytes = entry.paths.reduce(0) { $0 + Paths.diskUsage($1) }
            return entry
        }
        measured += dockerEntries()
        if let old = oldBuildsEntry() { measured.append(old) }
        return measured.filter { $0.sizeBytes > 0 }.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    public static func clean(_ entry: CacheEntry) -> CleanOutcome {
        guard entry.canClean else {
            return CleanOutcome(id: entry.id, ok: false, freedBytes: 0, message: "informational only")
        }
        // Image removal goes through an exact, freshly computed list (and two confirmations in the UI).
        if imageEntryIDs.contains(entry.id) {
            guard let items = imagesToRemove(entry.id) else {
                return CleanOutcome(id: entry.id, ok: false, freedBytes: 0, message: "docker could not be queried; nothing removed")
            }
            return removeImages(items, entryID: entry.id)  // counts what it frees itself
        }
        return Tally.counting(runOrEmpty(entry))
    }

    private static func runOrEmpty(_ entry: CacheEntry) -> CleanOutcome {
        // Only ever act on a definition we ship, never on caller-provided paths.
        let known = definitions().first { $0.id == entry.id }
        if let command = entry.command, Shell.which(command[0]) != nil,
           known?.command == command || entry.id.hasPrefix("docker-") {
            let r = Shell.run(command[0], Array(command.dropFirst()), timeout: 600)
            if !r.ok {
                let text = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                return CleanOutcome(id: entry.id, ok: false, freedBytes: 0, message: text.isEmpty ? "command failed" : text)
            }
            if entry.paths.isEmpty {
                return CleanOutcome(id: entry.id, ok: true, freedBytes: entry.sizeBytes, message: "ran `\(command.joined(separator: " "))`")
            }
            let after = entry.paths.reduce(Int64(0)) { $0 + Paths.diskUsage($1) }
            return CleanOutcome(id: entry.id, ok: true, freedBytes: max(0, entry.sizeBytes - after),
                                message: "ran `\(command.joined(separator: " "))`")
        }
        guard let known else {
            return CleanOutcome(id: entry.id, ok: false, freedBytes: 0, message: "unknown cache")
        }
        let fm = FileManager.default
        var failures = 0
        for dir in known.paths where Paths.isRealDirectory(dir) {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                do { try fm.removeItem(atPath: dir + "/" + name) } catch { failures += 1 }
            }
        }
        let after = known.paths.reduce(Int64(0)) { $0 + Paths.diskUsage($1) }
        return CleanOutcome(id: entry.id, ok: failures == 0, freedBytes: max(0, entry.sizeBytes - after),
                            message: failures == 0 ? "emptied" : "\(failures) items could not be removed")
    }
}
