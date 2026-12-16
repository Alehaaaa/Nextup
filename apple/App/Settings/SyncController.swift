import Foundation
import Observation
import NextupKit

/// WebDAV sync: keeps this device in step with the user's other Apple devices, and brings
/// accounts and addons over from the Flutter app's sync on the same account.
@MainActor
@Observable
final class SyncController {
    private let model: AppModel
    var account: WebDAVAccount { didSet { model.defaults.save(account, key: Self.accountKey) } }
    private(set) var isSyncing = false
    private var profileSyncQueued = false
    private(set) var lastSync: Date? { didSet { model.defaults.defaults.set(lastSync?.timeIntervalSince1970, forKey: Self.lastSyncKey) } }
    private(set) var lastError: String?
    /// Mirrors whether the Keychain holds a password, so views update when it changes.
    private(set) var hasPassword: Bool

    private static let accountKey = "nextup.webdav.account.v1"
    private static let lastSyncKey = "nextup.webdav.lastSync"

    init(model: AppModel) {
        self.model = model
        account = model.defaults.load(WebDAVAccount.self, key: Self.accountKey) ?? WebDAVAccount()
        let last = model.defaults.defaults.double(forKey: Self.lastSyncKey)
        lastSync = last > 0 ? Date(timeIntervalSince1970: last) : nil
        hasPassword = !model.secret(SecretKey.webDAVPassword).isEmpty
    }

    var password: String { model.secret(SecretKey.webDAVPassword) }
    var isConnected: Bool { hasPassword && account.endpoint != nil && !account.username.isEmpty }

    private func client() throws -> WebDAVClient {
        try WebDAVClient(account: account, password: password)
    }

    /// Signs in, then syncs straight away.
    func connect(account: WebDAVAccount, password: String) async throws {
        let candidate = try WebDAVClient(account: account, password: password)
        try await candidate.verify()
        self.account = account
        model.secrets.set(password, for: SecretKey.webDAVPassword)
        hasPassword = true
        await syncNow()
    }

    func disconnect() {
        model.secrets.set(nil, for: SecretKey.webDAVPassword)
        hasPassword = false
        lastSync = nil
        lastError = nil
    }

    func requestProfileSync() async {
        if isSyncing { profileSyncQueued = true }
        else { await syncNow() }
    }

    /// Pull, merge, push. Quiet when sync is not set up.
    func syncNow() async {
        guard !isSyncing, let client = try? client() else { return }
        let profile = account
        isSyncing = true
        defer {
            isSyncing = false
            if profileSyncQueued {
                profileSyncQueued = false
                if isConnected && account == profile { Task { await syncNow() } }
            }
        }
        do {
            try await syncSnapshot(client, profile: profile)
            guard isConnected, account == profile else { return }
            // After the native merge, so what the other devices saved is in place first; then push
            // anything the Flutter app's sync added.
            if await fillFromFlutter(client: client) {
                try await syncSnapshot(client, profile: profile)
            }
            guard isConnected, account == profile else { return }
            try await syncSources(client, profile: profile)
            guard isConnected, account == profile else { return }
            try await syncRatingChoices(client, profile: profile)
            guard isConnected, account == profile else { return }
            try await syncFollows(client, profile: profile)
            guard isConnected, account == profile else { return }
            lastSync = Date()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func syncFollows(_ client: WebDAVClient, profile: WebDAVAccount) async throws {
        while isConnected, account == profile, !Task.isCancelled {
            let before = model.directorFollows
            let synced = try await NativeSync.syncDirectorFollows(before, client: client, folder: profile.folder)
            guard isConnected, account == profile, !Task.isCancelled else { return }
            let current = model.directorFollows
            let resolved = DirectorFollow.merged(synced + current)
            if resolved != current { model.directorFollows = resolved }
            if resolved == synced { return }
        }
    }

    private func syncRatingChoices(_ client: WebDAVClient, profile: WebDAVAccount) async throws {
        while isConnected, account == profile, !Task.isCancelled {
            let local = model.ratingPreferencesState()
            let merged = try await NativeSync.syncRatingPreferences(local: local, client: client, folder: profile.folder)
            guard isConnected, account == profile, !Task.isCancelled else { return }
            guard local == model.ratingPreferencesState() else { continue }
            if let merged, merged != local { model.applyRatingPreferences(merged) }
            return
        }
    }

    private func syncSources(_ client: WebDAVClient, profile: WebDAVAccount) async throws {
        // Editing Settings during a pull must not undo the edit. Take another snapshot
        // in that case so the latest local choices can still reach the server.
        while isConnected, account == profile, !Task.isCancelled {
            let local = model.sourcePreferencesState()
            let merged = try await NativeSync.syncSourcePreferences(local: local, client: client, folder: profile.folder)
            guard isConnected, account == profile, !Task.isCancelled else { return }
            guard local == model.sourcePreferencesState() else { continue }
            if let merged, merged != local { model.applySourcePreferences(merged) }
            return
        }
    }

    private func syncSnapshot(_ client: WebDAVClient, profile: WebDAVAccount) async throws {
        while isConnected, account == profile, !Task.isCancelled {
            let local = model.syncState()
            let merged = try await NativeSync.sync(local: local, client: client, folder: profile.folder)
            guard isConnected, account == profile, !Task.isCancelled else { return }
            let current = model.syncState()
            let resolved = current.merged(with: merged)
            if resolved != current {
                model.apply(resolved, preservingTrakt: current.secrets[SecretKey.traktSession] != local.secrets[SecretKey.traktSession])
            }
            // Changes since the request started still need to reach the server.
            if resolved == merged { return }
        }
    }

    /// Reads the Flutter app's sync in the same folder and adds what is missing here.
    /// Returns a sentence for the Settings footer.
    func importFromFlutter() async throws -> String {
        let client = try client()
        let found = try await FlutterSync.read(client: client, folder: account.folder)
        let added = await merge(found, onlyMissing: false)
        await syncNow()

        var sentence = added.isEmpty ? "Everything from the Flutter app was already here."
                                     : "Imported " + ListFormatter.localizedString(byJoining: added) + "."
        if !found.notSupported.isEmpty {
            sentence += " Not in the native app yet: " + ListFormatter.localizedString(byJoining: found.notSupported) + "."
        }
        return sentence
    }

    /// Fills in what this device is missing from the Flutter app's sync in the same folder, once per
    /// launch, so connecting pCloud brings debrid keys and addons over without a separate step.
    /// Nothing set here is replaced.
    @ObservationIgnored private var checkedFlutter = false

    private func fillFromFlutter(client: WebDAVClient) async -> Bool {
        guard !checkedFlutter else { return false }
        checkedFlutter = true
        guard let found = try? await FlutterSync.read(client: client, folder: account.folder) else { return false }
        let added = await merge(found, onlyMissing: true)
        if !added.isEmpty { Log.info("Sync: filled in from the Flutter app: \(added.joined(separator: ", "))", "sync") }
        return !added.isEmpty
    }

    private func merge(_ found: FlutterSync.Import, onlyMissing: Bool) async -> [String] {
        var added: [String] = []
        func fill(_ value: String?, _ key: String, _ name: String) {
            guard let value else { return }
            let current = model.secret(key)
            guard current != value, !onlyMissing || current.isEmpty else { return }
            model.setSecret(value, for: key)
            added.append(name)
        }
        fill(found.realDebridKey, SecretKey.realDebridToken, "Real-Debrid")
        fill(found.torboxKey, SecretKey.torboxToken, "TorBox")
        fill(found.allDebridKey, SecretKey.allDebridToken, "AllDebrid")
        if let session = found.trakt, model.trakt.session == nil {
            model.trakt.session = session
            model.accountsChanged()
            added.append("Trakt")
        }
        var addons = 0
        let installed = Set(model.addons.map(\.manifestURL.absoluteString))
        for url in found.addonURLs {
            let normalized = (try? AddonClient.normalizeManifestURL(url))?.absoluteString ?? url
            guard !installed.contains(normalized) else { continue }
            if (try? await model.install(addonURL: url)) != nil { addons += 1 }
        }
        if addons > 0 { added.append(addons == 1 ? "1 addon" : "\(addons) addons") }
        return added
    }
}
