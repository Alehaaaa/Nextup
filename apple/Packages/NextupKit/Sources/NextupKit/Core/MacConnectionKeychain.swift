#if os(macOS)
import Foundation
import Security

/// One macOS Keychain item for Nextup's connections. Startup and background work
/// are noninteractive; only an explicit unlock can ask to open the consolidated item.
public final class MacConnectionKeychain: SecretStoring, @unchecked Sendable {
    enum Read {
        case found(Data)
        case missing
        case unavailable
        case protectedItem
    }

    struct Backend: Sendable {
        var read: @Sendable (_ service: String, _ account: String, _ interactive: Bool) -> Read
        var write: @Sendable (_ service: String, _ account: String, _ data: Data) -> Bool
        var remove: @Sendable (_ service: String) throws -> Void
    }

    private struct Vault: Codable {
        var values: [String: String] = [:]
        // A removed credential must not come back from an older app's Keychain item.
        var removed: Set<String> = []
    }

    public struct Status: Equatable, Sendable {
        public var locked: Bool
        public var legacyUnavailable: Bool
        public var canSyncConnections: Bool
        public var webDAVUnavailable: Bool
        public var confirmedVaultUnavailable: Bool
        public var confirmedUnsyncedConnections: Bool
    }

    private static let account = "connections.v1"
    private static let legacyKeys = SecretKey.synced + [
        SecretKey.webDAVPassword, SecretKey.amazonSession, "trakt.rejectedRefreshFingerprint"
    ]
    private let backend: Backend
    private let legacyService: String
    private let vaultService: String
    private let lock = NSLock()
    private var vault: Vault?
    private var unavailable: Set<String> = []
    private var confirmedUnavailable: Set<String> = []
    private var confirmedVaultUnavailable = false
    private var initialized = false
    private var unlocking = false

    public convenience init(service: String = "com.alehaaaa.nextup") {
        self.init(service: service, backend: Self.system)
    }

    init(service: String, backend: Backend) {
        legacyService = service
        vaultService = service + ".connections"
        self.backend = backend
    }

    public func string(for key: String) -> String? {
        lock.withLock {
            initializeIfNeeded()
            return vault?.values[key]
        }
    }

    public var status: Status {
        lock.withLock {
            initializeIfNeeded()
            return Status(locked: vault == nil,
                          legacyUnavailable: !unavailable.isEmpty,
                          canSyncConnections: vault != nil && unavailable.isDisjoint(with: SecretKey.synced),
                          webDAVUnavailable: confirmedUnavailable.contains(SecretKey.webDAVPassword),
                          confirmedVaultUnavailable: confirmedVaultUnavailable,
                          confirmedUnsyncedConnections: !confirmedUnavailable.isDisjoint(with: SecretKey.synced))
        }
    }

    /// Status only; views do not need to fetch credential contents to show a recovery badge.
    public func needsAccess(for key: String) -> Bool {
        lock.withLock {
            initializeIfNeeded()
            return confirmedVaultUnavailable || confirmedUnavailable.contains(key)
        }
    }

    public func set(_ value: String?, for key: String) {
        lock.withLock {
            initializeIfNeeded()
            guard var next = vault else { return }
            if let value, !value.isEmpty {
                next.values[key] = value
                next.removed.remove(key)
            } else {
                next.values.removeValue(forKey: key)
                next.removed.insert(key)
            }
            guard save(next) else { return }
            vault = next
            unavailable.remove(key)
            confirmedUnavailable.remove(key)
        }
    }

    /// A cloud backup may fill missing entries, but must not overwrite a working
    /// local connection or undo an explicit disconnect. Keep the whole batch atomic.
    public func restoreMissing(_ saved: [String: String]) throws -> Int {
        try lock.withLock {
            initializeIfNeeded()
            guard var next = vault else { throw CocoaError(.fileWriteNoPermission) }
            let candidate = saved.filter { key, value in
                SecretKey.synced.contains(key) && !value.isEmpty &&
                    next.values[key] == nil && !next.removed.contains(key)
            }
            guard !candidate.isEmpty else { return 0 }
            next.values.merge(candidate) { old, _ in old }
            guard save(next) else { throw CocoaError(.fileWriteNoPermission) }
            vault = next
            unavailable.subtract(candidate.keys)
            confirmedUnavailable.subtract(candidate.keys)
            return candidate.count
        }
    }

    /// The one interactive read is not performed under the store lock. This lets
    /// the app continue drawing from its cached state while macOS asks for access.
    public func unlock() {
        enum Request { case vault, legacySyncPassword, checkSilently }
        let request: Request? = lock.withLock {
            initializeIfNeeded()
            guard !unlocking else { return nil }
            unlocking = true
            if vault == nil { return .vault }
            // One existing WebDAV password can restore the rest from pCloud.
            // Never make interactive requests for the individual provider keys.
            if confirmedUnavailable.contains(SecretKey.webDAVPassword) { return .legacySyncPassword }
            return .checkSilently
        }
        guard let request else { return }
        let result: Read?
        switch request {
        case .vault: result = backend.read(vaultService, Self.account, true)
        case .legacySyncPassword: result = backend.read(legacyService, SecretKey.webDAVPassword, true)
        case .checkSilently: result = nil
        }
        lock.withLock {
            defer { unlocking = false }
            switch request {
            case .vault:
                if let result { accept(result) }
            case .legacySyncPassword:
                if case .found(let data) = result, let password = String(data: data, encoding: .utf8),
                   !password.isEmpty, var next = vault, next.values[SecretKey.webDAVPassword] == nil,
                   !next.removed.contains(SecretKey.webDAVPassword) {
                    next.values[SecretKey.webDAVPassword] = password
                    // A one-time authorization is valid for this session even if
                    // macOS temporarily refuses the consolidated write.
                    _ = save(next)
                    vault = next
                    unavailable.remove(SecretKey.webDAVPassword)
                    confirmedUnavailable.remove(SecretKey.webDAVPassword)
                }
                importReadableLegacy()
            case .checkSilently:
                importReadableLegacy()
            }
        }
    }

    /// Used only when the user explicitly resets Nextup. Migration never deletes
    /// legacy data, so older builds and inaccessible items are left untouched.
    public func removeAll() throws {
        try lock.withLock {
            guard !unlocking else { throw CocoaError(.userCancelled) }
            try backend.remove(legacyService)
            try backend.remove(vaultService)
            vault = Vault()
            unavailable = []
            confirmedUnavailable = []
            confirmedVaultUnavailable = false
            initialized = true
        }
    }

    private func initializeIfNeeded() {
        guard !initialized else { return }
        initialized = true
        accept(backend.read(vaultService, Self.account, false))
    }

    private func accept(_ result: Read) {
        switch result {
        case .found(let data):
            vault = try? JSONDecoder().decode(Vault.self, from: data)
            confirmedVaultUnavailable = vault == nil
        case .missing:
            vault = Vault()
            confirmedVaultUnavailable = false
        case .protectedItem:
            confirmedVaultUnavailable = true
            return
        case .unavailable: return
        }
        importReadableLegacy()
    }

    private func importReadableLegacy() {
        guard var next = vault else { return }
        var changed = false
        var blocked: Set<String> = []
        var confirmed: Set<String> = []
        for key in Self.legacyKeys where next.values[key] == nil && !next.removed.contains(key) {
            switch backend.read(legacyService, key, false) {
            case .found(let data):
                guard let value = String(data: data, encoding: .utf8), !value.isEmpty else { continue }
                next.values[key] = value
                changed = true
            case .missing: break
            case .unavailable: blocked.insert(key)
            case .protectedItem: blocked.insert(key); confirmed.insert(key)
            }
        }
        // Keep readable legacy credentials usable even if persisting the new item
        // fails. The old items were never changed and a later save can retry.
        if changed { _ = save(next) }
        vault = next
        unavailable = blocked
        confirmedUnavailable = confirmed
    }

    private func save(_ value: Vault) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        return backend.write(vaultService, Self.account, data)
    }

    private static func withoutInteraction(_ body: () -> OSStatus) -> OSStatus {
        MacKeychainInteraction.quietly(body)
    }

    private static func query(_ service: String, _ account: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        if let account { query[kSecAttrAccount as String] = account }
        return query
    }

    private static let system = Backend(
        read: { service, account, interactive in
            var request = query(service, account)
            request[kSecReturnData as String] = true
            request[kSecMatchLimit as String] = kSecMatchLimitOne
            var output: CFTypeRef?
            let read = { SecItemCopyMatching(request as CFDictionary, &output) }
            let status = interactive ? read() : withoutInteraction(read)
            if status == errSecSuccess, let data = output as? Data { return .found(data) }
            if status == errSecItemNotFound { return .missing }
            // An error alone is not evidence that the credential exists. Request
            // attributes only, with no UI and no password bytes, before showing it.
            var attributes = query(service, account)
            attributes[kSecReturnAttributes as String] = true
            attributes[kSecMatchLimit as String] = kSecMatchLimitOne
            var match: CFTypeRef?
            let probe = withoutInteraction { SecItemCopyMatching(attributes as CFDictionary, &match) }
            return probe == errSecSuccess ? .protectedItem : .unavailable
        },
        write: { service, account, data in
            let key = query(service, account)
            let fields: [String: Any] = [kSecValueData as String: data]
            return withoutInteraction {
                let status = SecItemUpdate(key as CFDictionary, fields as CFDictionary)
                guard status == errSecItemNotFound else { return status }
                var item = key.merging(fields) { _, new in new }
                item[kSecAttrLabel as String] = "Nextup Connections"
                return SecItemAdd(item as CFDictionary, nil)
            } == errSecSuccess
        },
        remove: { service in
            let status = withoutInteraction { SecItemDelete(query(service) as CFDictionary) }
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
            }
        }
    )
}
#endif
