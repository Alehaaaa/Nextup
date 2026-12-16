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
        result.progress = Array(WatchProgress.onePerTitle(progress + remote.progress).prefix(WatchProgressStore.cap))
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
        case damaged
        public var errorDescription: String? { "The sync file on the server could not be read." }
    }

    /// Pulls, merges and pushes. Returns the merged state for the app to apply.
    public static func sync(local: SyncState, client: WebDAVClient, folder: String) async throws -> SyncState {
        let base = FlutterSync.join(folder, folderName)
        try await client.makeFolders(base)
        let key = try await sharedKey(client: client, base: base)
        var merged = local
        if let sealed = try await client.getIfPresent(FlutterSync.join(base, "state.enc")) {
            guard let remote = try? open(sealed, key: key) else { throw Failure.damaged }
            merged = local.merged(with: remote)
            if merged == remote { return merged }
        }
        try await client.put(FlutterSync.join(base, "state.enc"), data: try seal(merged, key: key))
        return merged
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

    /// The key lives beside the data, like the Flutter app's `circle.authority`: whoever can sign in
    /// to the WebDAV account can read it. It keeps the file unreadable to anyone browsing a copy of it.
    static func sharedKey(client: WebDAVClient, base: String) async throws -> SymmetricKey {
        let path = FlutterSync.join(base, "key.json")
        if let data = try await client.getIfPresent(path),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let raw = (json["key"] as? String).flatMap({ Data(base64Encoded: $0) }), raw.count == 32 {
            return SymmetricKey(data: raw)
        }
        let key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        let json = try JSONSerialization.data(withJSONObject: ["version": 1, "key": raw.base64EncodedString()])
        try await client.put(path, data: json)
        return key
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
