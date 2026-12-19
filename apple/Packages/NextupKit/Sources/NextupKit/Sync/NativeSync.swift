import Foundation
import CryptoKit

/// Everything the native app keeps in step between iPhone, iPad and Mac. One small encrypted file:
/// `<folder>/nextup-native/state.enc`, next to the Flutter app's `debrify-sync` folder.
public struct SyncState: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version = SyncState.currentVersion
    /// When the settings below last changed on any device.
    public var settingsChangedAt: Date
    public var addons: [InstalledAddon]
    public var favorites: [MediaItem]
    public var watchlist: [MediaItem]
    /// Keychain values by `SecretKey` name (debrid keys, TMDB token, Trakt session).
    public var secrets: [String: String]
    /// Continue Watching; merged entry by entry, newest wins.
    public var progress: [WatchProgress]
    /// Nil in older sync files. A separate last-write-wins record tracks Hide and Undo.
    public var resumeVisibility: [ResumeVisibility]?
    /// The app's Home setup (rows on and off, their order, collections, card style), as the app
    /// encodes it. Optional so files written before it existed still read.
    public var homeLayout: Data?

    public init(settingsChangedAt: Date, addons: [InstalledAddon], favorites: [MediaItem], watchlist: [MediaItem],
                secrets: [String: String], progress: [WatchProgress]) {
        self.settingsChangedAt = settingsChangedAt
        self.addons = addons
        self.favorites = favorites
        self.watchlist = watchlist
        self.secrets = secrets
        self.progress = progress
    }

    /// Settings: the side changed most recently wins as a whole. Progress: per title, newest wins.
    public func merged(with remote: SyncState) -> SyncState {
        var result = remote.settingsChangedAt > settingsChangedAt ? remote : self
        result.progress = WatchProgressStore.capped(progress + remote.progress)
        let visibility = ResumeVisibility.merged((resumeVisibility ?? []) + (remote.resumeVisibility ?? []))
        result.resumeVisibility = visibility.isEmpty ? nil : visibility
        return result
    }
}

/// Independently dated so Home, accounts and watch activity can't overwrite source choices.
public struct SourcePreferencesState<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    public var changedAt: Date
    public var values: Value

    public init(changedAt: Date, values: Value) {
        self.changedAt = changedAt
        self.values = values
    }
}

public enum NativeSync {
    static let folderName = "nextup-native"

    public enum Failure: Error, LocalizedError {
        case damaged, contention
        public var errorDescription: String? {
            switch self {
            case .damaged: return "The sync file on the server could not be read."
            case .contention: return "Another device just synced. Try again shortly."
            }
        }
    }

    /// Restore credentials from an existing profile without publishing local settings,
    /// creating any remote files, or treating a damaged backup as an empty profile.
    public static func readSavedConnections(client: WebDAVClient, folder: String) async throws -> [String: String] {
        let base = FlutterSync.join(folder, folderName)
        guard let state = try await client.getIfPresent(FlutterSync.join(base, "state.enc")) else { return [:] }
        let existingKey = try await client.getIfPresent(FlutterSync.join(base, "key.json"))
        guard let existingKey, let key = decodeStoredKey(existingKey),
              let decoded = try? open(state, key: key) else { throw Failure.damaged }
        return decoded.secrets.filter { SecretKey.synced.contains($0.key) && !$0.value.isEmpty }
    }

    private static func decodeStoredKey(_ data: Data) -> SymmetricKey? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = (json["key"] as? String).flatMap({ Data(base64Encoded: $0) }), raw.count == 32
        else { return nil }
        return SymmetricKey(data: raw)
    }

    /// Pulls, merges and pushes. Returns the merged state for the app to apply.
    public static func sync(local: SyncState, client: WebDAVClient, folder: String) async throws -> SyncState {
        let base = FlutterSync.join(folder, folderName)
        try await client.makeFolders(base)
        let key = try await sharedKey(client: client, base: base)
        let path = FlutterSync.join(base, "state.enc")
        // An independent copy survives writes by older app releases that drop optional fields.
        let visibilityPath = FlutterSync.join(base, "resume-visibility.enc")
        var input = local
        if let sealed = try await client.getIfPresent(visibilityPath) {
            guard let visibility = try? open(sealed, key: key).resumeVisibility else { throw Failure.damaged }
            input.resumeVisibility = ResumeVisibility.merged((local.resumeVisibility ?? []) + visibility)
        }
        for _ in 0..<5 {
            let remote = try await client.getRevision(path)
            var merged = input
            var needsWrite = true
            if let sealed = remote.data {
                guard let decoded = try? open(sealed, key: key) else { throw Failure.damaged }
                merged = input.merged(with: decoded)
                needsWrite = merged != decoded
            }
            if needsWrite {
                guard try await client.putRevision(path, data: seal(merged, key: key),
                                                   etag: remote.etag, exists: remote.data != nil) else { continue }
            }
            if let visibility = merged.resumeVisibility, !visibility.isEmpty {
                var published = false
                for _ in 0..<5 {
                    let previous = try await client.getRevision(visibilityPath)
                    var entries: [ResumeVisibility] = []
                    if let data = previous.data {
                        guard let saved = try? open(data, key: key).resumeVisibility else { throw Failure.damaged }
                        entries = saved
                    }
                    let resolved = ResumeVisibility.merged(visibility + entries)
                    merged.resumeVisibility = resolved
                    if resolved == entries { published = true; break }
                    let snapshot = SyncState(settingsChangedAt: .distantPast, addons: [], favorites: [], watchlist: [],
                                             secrets: [:], progress: [])
                    var payload = snapshot
                    payload.resumeVisibility = resolved
                    if try await client.putRevision(visibilityPath, data: seal(payload, key: key),
                                                    etag: previous.etag, exists: previous.data != nil) {
                        published = true
                        break
                    }
                }
                guard published else { throw Failure.contention }
            }
            return merged
        }
        throw Failure.contention
    }

    /// Called after the main sync has prepared the folder and key. Older app versions only
    /// write state.enc, so they cannot erase this record during a staggered rollout.
    public static func syncSourcePreferences<Value>(
        local: SourcePreferencesState<Value>?, client: WebDAVClient, folder: String
    ) async throws -> SourcePreferencesState<Value>? {
        let base = FlutterSync.join(folder, folderName)
        let path = FlutterSync.join(base, "source-preferences.enc")
        let stored = try await client.getIfPresent(path)
        guard stored != nil || local != nil else { return nil }

        let key = try await sharedKey(client: client, base: base)
        let context = Data("nextup-native-source-preferences-v1".utf8)
        if let stored {
            guard let box = try? AES.GCM.SealedBox(combined: stored),
                  let clear = try? AES.GCM.open(box, using: key, authenticating: context),
                  let remote = try? JSONDecoder().decode(SourcePreferencesState<Value>.self, from: clear)
            else { throw Failure.damaged }
            // A pre-upgrade seed never replaces an existing remote profile, even another seed.
            if local.map({ $0.changedAt <= remote.changedAt }) ?? true { return remote }
        }

        guard let local else { return nil }
        let box = try AES.GCM.seal(try JSONEncoder().encode(local), using: key, authenticating: context)
        guard let combined = box.combined else { throw Failure.damaged }
        try await client.put(path, data: combined)
        return local
    }

    /// Ratings have their own encrypted record so older clients and unrelated edits cannot erase them.
    public static func syncRatingPreferences(
        local: SourcePreferencesState<RatingPreferences>?, client: WebDAVClient, folder: String
    ) async throws -> SourcePreferencesState<RatingPreferences>? {
        let base = FlutterSync.join(folder, folderName)
        let path = FlutterSync.join(base, "rating-preferences.enc")
        let context = Data("nextup-native-rating-preferences-v1".utf8)
        let key = try await sharedKey(client: client, base: base)
        for _ in 0..<5 {
            let revision = try await client.getRevision(path)
            if let stored = revision.data {
                guard let box = try? AES.GCM.SealedBox(combined: stored),
                      let clear = try? AES.GCM.open(box, using: key, authenticating: context),
                      let remote = try? JSONDecoder().decode(SourcePreferencesState<RatingPreferences>.self, from: clear)
                else { throw Failure.damaged }
                if local.map({ $0.changedAt <= remote.changedAt }) ?? true { return remote }
            }
            guard let local else { return nil }
            let box = try AES.GCM.seal(try JSONEncoder().encode(local), using: key, authenticating: context)
            guard let combined = box.combined else { throw Failure.damaged }
            if try await client.putRevision(path, data: combined, etag: revision.etag, exists: revision.data != nil) { return local }
        }
        throw Failure.contention
    }

    /// The key lives beside the data, like the Flutter app's `circle.authority`: whoever can sign in
    /// to the WebDAV account can read it. It keeps the file unreadable to anyone browsing a copy of it.
    static func sharedKey(client: WebDAVClient, base: String) async throws -> SymmetricKey {
        let path = FlutterSync.join(base, "key.json")
        for _ in 0..<5 {
            if let data = try await client.getIfPresent(path) {
                guard let key = decodeStoredKey(data) else { throw Failure.damaged }
                return key
            }
            let key = SymmetricKey(size: .bits256)
            let raw = key.withUnsafeBytes { Data($0) }
            let json = try JSONSerialization.data(withJSONObject: ["version": 1, "key": raw.base64EncodedString()])
            if try await client.putRevision(path, data: json, etag: nil, exists: false) { return key }
        }
        throw Failure.contention
    }

    static let associatedData = Data("nextup-native-sync-v1".utf8)

    static func seal(_ state: SyncState, key: SymmetricKey) throws -> Data {
        // Default date coding keeps dates exact, so an unchanged state compares equal after a round trip.
        let box = try AES.GCM.seal(try JSONEncoder().encode(state), using: key, authenticating: associatedData)
        guard let combined = box.combined else { throw Failure.damaged }
        return combined
    }

    static func open(_ data: Data, key: SymmetricKey) throws -> SyncState {
        let clear = try AES.GCM.open(try AES.GCM.SealedBox(combined: data), using: key, authenticating: associatedData)
        return try JSONDecoder().decode(SyncState.self, from: clear)
    }
}
