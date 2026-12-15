import Foundation
#if canImport(Security)
import Security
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
