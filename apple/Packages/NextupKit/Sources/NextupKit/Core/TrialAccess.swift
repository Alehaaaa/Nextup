import Foundation

/// A private, device-local pilot, not a licensing or distribution boundary.
public final class TrialAccess: @unchecked Sendable {
    public enum Status: Equatable, Sendable {
        case notStarted, needsInvite(until: Date), active(until: Date), expired, locked
    }

    public static let duration: TimeInterval = 30 * 24 * 60 * 60
    private let store: SecretStoring
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private static let expired = "trial.expired"
    private static let receipt = "trial.receipt"
    private static let allDebrid = "trial.alldebrid"
    private static let omdb = "trial.omdb"
    private static let tmdb = "trial.tmdb"

    public init(store: SecretStoring, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.now = now
    }

    public var status: Status {
        lock.lock(); defer { lock.unlock() }
        return check()
    }

    @discardableResult
    public func activate(allDebrid: String, omdb: String?, tmdb: String? = nil) -> Bool {
        lock.lock(); defer { lock.unlock() }
        switch check() {
        case .notStarted, .needsInvite: break
        case .active, .expired, .locked: return false
        }
        let debrid = allDebrid.trimmingCharacters(in: .whitespacesAndNewlines)
        let rating = omdb?.trimmingCharacters(in: .whitespacesAndNewlines)
        let metadata = tmdb?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !debrid.isEmpty else { return false }
        store.set(debrid, for: Self.allDebrid)
        store.set(rating, for: Self.omdb)
        store.set(metadata, for: Self.tmdb)
        guard store.string(for: Self.allDebrid) == debrid,
              store.string(for: Self.omdb) == ((rating?.isEmpty ?? true) ? nil : rating),
              store.string(for: Self.tmdb) == ((metadata?.isEmpty ?? true) ? nil : metadata) else {
            clearCredentials()
            return false
        }
        if store.string(for: Self.receipt) == nil {
            let stamp = String(now().timeIntervalSince1970)
            store.set(stamp, for: Self.receipt)
            guard store.string(for: Self.receipt) == stamp else { clearCredentials(); return false }
        }
        if case .active = check() { return true }
        clearCredentials()
        return false
    }

    public func unlockCredentials() -> Bool {
        (store as? TrialCredentialControl)?.unlock() ?? true
    }

    /// Revoke this installation's access without touching the original trial clock.
    /// The invite remains on the server and must be entered again.
    public func resetAccess() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard check() != .locked else { return false }
        let keys = [Self.allDebrid, Self.omdb, Self.tmdb]
        if let managed = store as? TrialCredentialControl { return managed.eraseCredentials(keys) }
        clearCredentials()
        return keys.allSatisfy { store.string(for: $0) == nil }
    }

    public func allDebridKey() -> String? { credential(Self.allDebrid) }
    public func omdbKey() -> String? { credential(Self.omdb) }
    public func tmdbToken() -> String? { credential(Self.tmdb) }

    /// Older trials can add metadata without changing their start date or existing keys.
    public func addTMDB(_ value: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard case .active = check(), store.string(for: Self.tmdb) == nil,
              !value.isEmpty else { return false }
        store.set(value, for: Self.tmdb)
        return store.string(for: Self.tmdb) == value
    }

    private func credential(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard case .active = check() else { return nil }
        return store.string(for: key)
    }

    private func check() -> Status {
        if let managed = store as? TrialCredentialControl, !managed.isAvailable { return .locked }
        if store.string(for: Self.expired) != nil {
            clearCredentials()
            return .expired
        }
        guard let receipt = store.string(for: Self.receipt) else { return .notStarted }
        if let stamp = Double(receipt), stamp.isFinite {
            let start = Date(timeIntervalSince1970: stamp)
            let end = start.addingTimeInterval(Self.duration)
            let current = now()
            if current >= start && current < end {
                return store.string(for: Self.allDebrid)?.isEmpty == false
                    ? .active(until: end) : .needsInvite(until: end)
            }
            // Mark permanently expired before cleanup; a subsequent clock change cannot revive it.
            store.set("1", for: Self.expired)
        }
        clearCredentials()
        return .expired
    }

    private func clearCredentials() {
        for key in [Self.allDebrid, Self.omdb, Self.tmdb] {
            if store.string(for: key) != nil { store.set(nil, for: key) }
        }
    }
}
