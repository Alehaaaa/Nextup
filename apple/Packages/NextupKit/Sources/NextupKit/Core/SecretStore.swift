import Foundation
#if canImport(Security)
import Security
#endif
#if os(macOS)
import LocalAuthentication
#endif

/// Where API keys and OAuth tokens live. The Keychain on Apple platforms,
/// an in-memory dictionary elsewhere (tests on Linux).
public protocol SecretStoring: Sendable {
    func string(for key: String) -> String?
    func set(_ value: String?, for key: String)
}

public enum SecretKey {
    public static let realDebridToken = "realdebrid.apiKey"
    public static let torboxToken = "torbox.apiKey"
    public static let allDebridToken = "alldebrid.apiKey"
    public static let tmdbToken = "tmdb.readAccessToken"
    public static let traktSession = "trakt.session"
    public static let webDAVPassword = "webdav.password"
    public static let simklToken = "simkl.accessToken"
    public static let mdblistKey = "mdblist.apiKey"
    public static let omdbKey = "omdb.apiKey"
    /// Cookies from the in-app Amazon sign-in, for live X-Ray. Device-tied, so never synced.
    public static let amazonSession = "amazon.session"

    /// What sync carries between the user's devices.
    public static let synced = [realDebridToken, torboxToken, allDebridToken, tmdbToken, traktSession, simklToken, mdblistKey, omdbKey]
}

public final class KeychainSecretStore: SecretStoring, @unchecked Sendable {
    private let service: String
    /// Every instance shares this: views ask whether a service is connected each time they draw,
    /// and a Keychain read can take tens of milliseconds. Nothing but this class writes these items.
    private static let shared = SharedValues()
    private final class SharedValues: @unchecked Sendable {
        let lock = NSLock()
        /// A nil inside means the Keychain has no such item.
        var values: [String: String?] = [:]
    }
    private var lock: NSLock { Self.shared.lock }
    #if !canImport(Security)
    private var memory: [String: String] = [:]
    #endif

    public init(service: String = "com.alehaaaa.nextup") {
        self.service = service
    }

    /// Erases this store's service only, never another profile or the separate trial receipt.
    public func removeAll() throws {
        lock.lock(); defer { lock.unlock() }
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        let prefix = "\(service)|"
        Self.shared.values = Self.shared.values.filter { !$0.key.hasPrefix(prefix) }
        #else
        memory.removeAll()
        #endif
    }

    public func string(for key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        #if canImport(Security)
        let name = "\(service)|\(key)"
        if let known = Self.shared.values[name] { return known }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        // Any other failure, such as a locked Keychain, is asked again next time.
        if status == errSecItemNotFound { Self.shared.values[name] = .some(nil) }
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        let value = String(data: data, encoding: .utf8)
        Self.shared.values[name] = .some(value)
        return value
        #else
        return memory[key]
        #endif
    }

    public func set(_ value: String?, for key: String) {
        lock.lock(); defer { lock.unlock() }
        #if canImport(Security)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        Self.shared.values["\(service)|\(key)"] = nil
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
        #else
        memory[key] = (value?.isEmpty ?? true) ? nil : value
        #endif
    }
}

/// Test double.
public final class MemorySecretStore: SecretStoring, @unchecked Sendable {
    private var values: [String: String]
    private let lock = NSLock()
    public init(_ values: [String: String] = [:]) { self.values = values }
    public func string(for key: String) -> String? { lock.lock(); defer { lock.unlock() }; return values[key] }
    public func set(_ value: String?, for key: String) {
        lock.lock(); defer { lock.unlock() }
        values[key] = (value?.isEmpty ?? true) ? nil : value
    }
}

/// Small Codable persistence on top of `UserDefaults` for non-secret state
/// (installed addons, continue watching, preferences).
public struct DefaultsStore: @unchecked Sendable {
    public let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    public func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    public func remove(_ key: String) { defaults.removeObject(forKey: key) }
}

/// A credential store that separates silent background access from a deliberate unlock.
public protocol TrialCredentialControl: SecretStoring {
    var isAvailable: Bool { get }
    func unlock() -> Bool
    func eraseCredentials(_ keys: [String]) -> Bool
}

#if os(macOS)
/// Legacy Keychain interaction is process-wide. The Trial store and the
/// connection vault must use the same lock when they temporarily suppress it.
enum MacKeychainInteraction {
    private static let lock = NSLock()

    static func quietly(_ operation: () -> OSStatus) -> OSStatus {
        lock.withLock {
            var allowed: DarwinBoolean = true
            guard SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess else {
                return errSecInteractionNotAllowed
            }
            let status = SecKeychainSetUserInteractionAllowed(false)
            guard status == errSecSuccess else { return status }
            defer { _ = SecKeychainSetUserInteractionAllowed(allowed.boolValue) }
            return operation()
        }
    }
}

/// The private Mac trial uses one login-Keychain item. Rebuilding an ad-hoc-signed
/// app can invalidate its old Keychain ACL; do not prompt from a lookup or render.
public final class MacTrialKeychainStore: TrialCredentialControl, @unchecked Sendable {
    private enum Item { case record, oldExpiry, oldReceipt }
    private enum Read { case found(Data), missing, blocked }
    private let service: String
    private let legacy: String
    private let lock = NSLock()
    private var values: [String: String]?
    private var blocked: Item?
    private var unlocking = false
    private var persisted = false

    public init(service: String, legacy: String) {
        self.service = service
        self.legacy = legacy
    }

    public var isAvailable: Bool {
        lock.withLock {
            loadQuietly()
            return values != nil
        }
    }

    public func string(for key: String) -> String? {
        lock.withLock {
            loadQuietly()
            return values?[key]
        }
    }

    public func set(_ value: String?, for key: String) {
        lock.withLock {
            loadQuietly()
            guard var next = values else { return }
            next[key] = (value?.isEmpty == true) ? nil : value
            if next != values { _ = save(next) }
        }
    }

    public func eraseCredentials(_ keys: [String]) -> Bool {
        lock.withLock {
            loadQuietly()
            guard var next = values else { return false }
            keys.forEach { next.removeValue(forKey: $0) }
            if next != values, !save(next) { return false }
            // Remove obsolete individual secrets, but keep the historical clock.
            var removedAll = true
            for key in keys {
                let query = itemQuery(service: legacy, account: key)
                let result = Self.quiet { SecItemDelete(query as CFDictionary) }
                if result != errSecSuccess && result != errSecItemNotFound { removedAll = false }
            }
            return removedAll
        }
    }

    /// The caller invokes this once per explicit click. At most one read in this
    /// method allows macOS to show its password dialog.
    public func unlock() -> Bool {
        let target: Item? = lock.withLock {
            loadQuietly()
            guard values == nil, !unlocking, let blocked else { return nil }
            unlocking = true
            return blocked
        }
        guard let target else { return isAvailable }
        let result = read(target, interactive: true)
        return lock.withLock {
            unlocking = false
            switch result {
            case .found(let data):
                switch target {
                case .record:
                    if let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
                        values = decoded
                        persisted = true
                    }
                case .oldExpiry:
                    _ = save(["trial.expired": "1"])
                case .oldReceipt:
                    if let receipt = String(data: data, encoding: .utf8) {
                        _ = save(["trial.receipt": receipt])
                    }
                }
            case .missing:
                blocked = nil
                loadQuietly()
            case .blocked:
                break
            }
            if values != nil { blocked = nil }
            return values != nil
        }
    }

    private func loadQuietly() {
        guard values == nil, blocked == nil, !unlocking else { return }
        switch read(.record) {
        case .found(let data):
            values = try? JSONDecoder().decode([String: String].self, from: data)
            persisted = values != nil
            if values == nil { blocked = .record }
            return
        case .blocked: blocked = .record; return
        case .missing: break
        }
        switch read(.oldExpiry) {
        case .found:
            if !save(["trial.expired": "1"]) { blocked = .oldExpiry }
            return
        case .blocked: blocked = .oldExpiry; return
        case .missing: break
        }
        switch read(.oldReceipt) {
        case .found(let data):
            guard let receipt = String(data: data, encoding: .utf8),
                  save(["trial.receipt": receipt]) else { blocked = .oldReceipt; return }
        case .blocked: blocked = .oldReceipt
        case .missing: values = [:]
        }
    }

    private func itemQuery(service: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private func read(_ item: Item, interactive: Bool = false) -> Read {
        var query: [String: Any]
        switch item {
        case .record: query = itemQuery(service: service, account: "trial.state")
        case .oldExpiry: query = itemQuery(service: legacy, account: "trial.expired")
        case .oldReceipt: query = itemQuery(service: legacy, account: "trial.receipt")
        }
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        var result: CFTypeRef?
        let operation = { SecItemCopyMatching(query as CFDictionary, &result) }
        let status = interactive ? operation() : Self.quiet(operation)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess, let data = result as? Data else { return .blocked }
        return .found(data)
    }

    private func save(_ next: [String: String]) -> Bool {
        guard let data = try? JSONEncoder().encode(next) else { return false }
        let query = itemQuery(service: service, account: "trial.state")
        let attributes = [kSecValueData as String: data]
        let result = Self.quiet {
            if persisted { return SecItemUpdate(query as CFDictionary, attributes as CFDictionary) }
            return SecItemAdd(query.merging(attributes) { _, rhs in rhs } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { return false }
        values = next
        persisted = true
        return true
    }

    private static func quiet(_ operation: () -> OSStatus) -> OSStatus {
        MacKeychainInteraction.quietly(operation)
    }
}
#endif
