import Foundation

/// The providers catalog the Flutter app downloads from (gitlab.com/mediacontent/search-engines),
/// and the provider files installed on this device.
public final class ProviderStore: @unchecked Sendable {
    public struct CatalogEntry: Hashable, Sendable, Identifiable {
        public var name: String
        public var path: String
        /// "torrents/pirate_bay.yaml" → "pirate_bay".
        public var id: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    }

    static let rawBase = "https://gitlab.com/mediacontent/search-engines/-/raw/main/"
    static let catalogPath = "torrents/metadata.yaml"

    private let directory: URL
    private let defaults: UserDefaults
    private let http: HTTPClient
    private let lock = NSLock()
    private static let disabledKey = "nextup.providers.disabled"
    private static let defaultsPreparedKey = "nextup.providers.defaultInstall.v1"
    private static let defaultsStartedKey = "nextup.providers.defaultInstallStarted.v1"
    private static let removedKey = "nextup.providers.removed"
    private var preparingDefaults = false

    private static func safeID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 100 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    public init(directory: URL? = nil, defaults: UserDefaults = .standard, http: HTTPClient = .shared) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nextup/Providers", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.directory = base
        self.defaults = defaults
        self.http = http
    }

    // MARK: Catalog

    public func catalog() async throws -> [CatalogEntry] {
        let (data, response) = try await http.data("GET", try URL.build(Self.rawBase + Self.catalogPath))
        guard (200..<300).contains(response.statusCode), case let text = TextDecoding.string(from: data), !text.isEmpty else {
            throw HTTPError.status(response.statusCode, "The providers list could not be downloaded.")
        }
        let root = try MiniYAML.parse(text) as? [String: Any]
        return (root?["engines"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let name = entry["name"] as? String, let path = entry["path"] as? String else { return nil }
            let candidate = CatalogEntry(name: name, path: path)
            guard Self.catalogURL(for: candidate) != nil else { return nil }
            return candidate
        }
    }

    private static func catalogURL(for entry: CatalogEntry) -> URL? {
        guard safeID(entry.id), entry.path == "torrents/\(entry.id).yaml" else { return nil }
        return URL(string: rawBase + entry.path)
    }

    private func definition(_ entry: CatalogEntry) async throws -> (TorrentEngine, String) {
        guard let url = Self.catalogURL(for: entry) else { throw TorrentEngine.Failure.invalid("unrecognised catalog path") }
        let (data, response) = try await http.data("GET", url, timeout: 12)
        guard (200..<300).contains(response.statusCode) else { throw HTTPError.status(response.statusCode, entry.name) }
        guard data.count <= 262_144, !data.isEmpty else { throw TorrentEngine.Failure.invalid("invalid catalog response size") }
        let yaml = TextDecoding.string(from: data)
        let engine = try TorrentEngine(yaml: yaml)
        guard engine.id == entry.id, Self.safeID(engine.id) else { throw TorrentEngine.Failure.invalid("catalog ID did not match") }
        return (engine, yaml)
    }

    /// Downloads one provider file, checks it, and saves it.
    @discardableResult
    public func install(_ entry: CatalogEntry) async throws -> TorrentEngine {
        let (engine, yaml) = try await definition(entry)
        try persist(engine, yaml: yaml, automatic: false)
        return engine
    }

    /// Saves a provider file the user picked or pasted.
    @discardableResult
    public func install(yaml: String) throws -> TorrentEngine {
        let engine = try TorrentEngine(yaml: yaml)
        try persist(engine, yaml: yaml, automatic: false)
        return engine
    }

    @discardableResult
    private func persist(_ engine: TorrentEngine, yaml: String, automatic: Bool) throws -> Bool {
        guard Self.safeID(engine.id) else { throw TorrentEngine.Failure.invalid("invalid ID") }
        return try lock.withLock {
            var removed = Set(defaults.stringArray(forKey: Self.removedKey) ?? [])
            let path = directory.appendingPathComponent("\(engine.id).yaml")
            if automatic, removed.contains(engine.id) || FileManager.default.fileExists(atPath: path.path) {
                return false
            }
            try Data(yaml.utf8).write(to: path, options: .atomic)
            if !automatic { removed.remove(engine.id); defaults.set(removed.sorted(), forKey: Self.removedKey) }
            return true
        }
    }

    public func remove(id: String) {
        guard Self.safeID(id) else { return }
        lock.withLock {
            var removed = Set(defaults.stringArray(forKey: Self.removedKey) ?? [])
            removed.insert(id)
            defaults.set(removed.sorted(), forKey: Self.removedKey)
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(id).yaml"))
        }
    }

    /// First-run defaults, shared by iOS and macOS. An existing provider
    /// setup is left alone. Interrupted first runs resume only missing files.
    /// Definitions are fetched, not executed, here; search starts on demand.
    @discardableResult
    public func installDefaultsIfNeeded() async -> Int {
        let alreadyInstalled = Set(installed().map(\.id))
        let start = lock.withLock {
            guard !preparingDefaults, !defaults.bool(forKey: Self.defaultsPreparedKey) else { return false }
            if !defaults.bool(forKey: Self.defaultsStartedKey),
               (!alreadyInstalled.isEmpty || defaults.object(forKey: Self.disabledKey) != nil ||
                defaults.object(forKey: Self.removedKey) != nil) {
                defaults.set(true, forKey: Self.defaultsPreparedKey)
                return false
            }
            defaults.set(true, forKey: Self.defaultsStartedKey)
            preparingDefaults = true
            return true
        }
        guard start else { return 0 }
        defer { lock.withLock { preparingDefaults = false } }
        guard let catalog = try? await catalog(), !catalog.isEmpty else { return 0 }
        var seen = Set<String>()
        let entries = catalog.filter { seen.insert($0.id).inserted && !alreadyInstalled.contains($0.id) }
        var count = 0
        var failed = false
        for offset in stride(from: 0, to: entries.count, by: 3) {
            let batch = entries[offset..<min(offset + 3, entries.count)]
            guard !Task.isCancelled else { return count }
            await withTaskGroup(of: Bool?.self) { group in
                for entry in batch {
                    group.addTask { [self] in
                        do {
                            let (engine, yaml) = try await definition(entry)
                            try Task.checkCancellation()
                            return try persist(engine, yaml: yaml, automatic: true)
                        } catch { return nil }
                    }
                }
                for await result in group {
                    if let result { if result { count += 1 } } else { failed = true }
                }
            }
        }
        if !failed, !Task.isCancelled {
            lock.withLock {
                defaults.set(true, forKey: Self.defaultsPreparedKey)
                defaults.removeObject(forKey: Self.defaultsStartedKey)
            }
        }
        return count
    }

    // MARK: Installed

    public func installed() -> [TorrentEngine] {
        lock.lock(); defer { lock.unlock() }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "yaml" }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .compactMap { try? TorrentEngine(yaml: $0) }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    public func isEnabled(_ id: String) -> Bool {
        lock.withLock { !(defaults.stringArray(forKey: Self.disabledKey) ?? []).contains(id) }
    }

    public func setEnabled(_ enabled: Bool, id: String) {
        guard Self.safeID(id) else { return }
        lock.withLock {
            var disabled = Set(defaults.stringArray(forKey: Self.disabledKey) ?? [])
            if enabled { disabled.remove(id) } else { disabled.insert(id) }
            defaults.set(disabled.sorted(), forKey: Self.disabledKey)
        }
    }

    public var enabledEngines: [TorrentEngine] { installed().filter { isEnabled($0.id) } }

    // MARK: Searching

    /// Asks every enabled provider at once. Shows get episode-matched results (or season packs).
    public func search(_ query: TorrentQuery) async -> (results: [TorrentResult], failed: [String]) {
        let engines = enabledEngines.filter(\.supportsTitles)
        var results: [TorrentResult] = []
        var failed: [String] = []
        await withTaskGroup(of: (String, [TorrentResult]?).self) { group in
            for engine in engines {
                group.addTask {
                    do { return (engine.displayName, try await engine.search(query)) } catch { return (engine.displayName, nil) }
                }
            }
            for await (name, found) in group {
                if let found { results += found } else { failed.append(name) }
            }
        }
        if query.isSeries, let season = query.season, let episode = query.episode {
            results = results.filter { Self.fits($0.name, season: season, episode: episode) }
        }
        var seen = Set<String>()
        results = results.filter { seen.insert($0.infoHash).inserted }
            .sorted { ($0.seeders ?? 0) > ($1.seeders ?? 0) }
        return (results, failed.sorted())
    }

    /// Like `search`, but hands over each provider's results as soon as it answers, so the list can
    /// fill in while slow providers are still working. A provider gets `deadline` seconds in all.
    public func searchEach(_ query: TorrentQuery, deadline: Double = 10) -> AsyncStream<(name: String, results: [TorrentResult]?)> {
        let engines = enabledEngines.filter(\.supportsTitles)
        return AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: (String, [TorrentResult]?).self) { group in
                    for engine in engines {
                        group.addTask {
                            let started = Date()
                            do {
                                var found = try await Self.within(deadline) { try await engine.search(query) }
                                if query.isSeries, let season = query.season, let episode = query.episode {
                                    found = found.filter { Self.fits($0.name, season: season, episode: episode) }
                                }
                                Log.info("\(engine.displayName): \(found.count) in \(String(format: "%.1f", Date().timeIntervalSince(started))) s", "providers")
                                return (engine.displayName, found)
                            } catch {
                                Log.error("\(engine.displayName) after \(String(format: "%.1f", Date().timeIntervalSince(started))) s: \(error is CancellationError ? "too slow" : Log.describe(error))", "providers")
                                return (engine.displayName, nil)
                            }
                        }
                    }
                    for await (name, found) in group { continuation.yield((name, found)) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Runs `operation`, giving up after `seconds`.
    static func within<T: Sendable>(_ seconds: Double, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw CancellationError()
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    /// The episode itself, or a pack for its season (or the whole show) with no other episode named.
    static func fits(_ name: String, season: Int, episode: Int) -> Bool {
        if EpisodeMatcher.matches(name, season: season, episode: episode) { return true }
        let lower = name.lowercased()
        let namesAnEpisode = lower.range(of: #"s\d{1,2}[ ._-]*e\d{1,3}|\d{1,2}x\d{2}"#, options: .regularExpression) != nil
        if namesAnEpisode { return false }
        let seasonPack = lower.range(of: #"(s0*\#(season)(?!\d)|season[ ._-]*0*\#(season)(?!\d))"#, options: .regularExpression) != nil
        let complete = lower.contains("complete") || lower.range(of: #"s\d{1,2}[ ._-]*-[ ._-]*s?\d{1,2}"#, options: .regularExpression) != nil
        return seasonPack || complete
    }
}
