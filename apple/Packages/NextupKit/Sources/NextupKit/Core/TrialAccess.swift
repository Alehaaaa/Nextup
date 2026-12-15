import Foundation

/// A private, device-local pilot, not a licensing or distribution boundary.
public final class TrialAccess: @unchecked Sendable {
    public enum Status: Equatable, Sendable {
        case notStarted, active(until: Date), expired
    }

    public static let duration: TimeInterval = 30 * 24 * 60 * 60
    private let store: SecretStoring
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private static let expired = "trial.expired"
    private static let receipt = "trial.receipt"
    private static let allDebrid = "trial.alldebrid"
    private static let omdb = "trial.omdb"

    public init(store: SecretStoring, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.now = now
    }

    public var status: Status {
        lock.lock(); defer { lock.unlock() }
        return check()
    }

    @discardableResult
    public func activate(allDebrid: String, omdb: String?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard check() == .notStarted else { return false }
        let debrid = allDebrid.trimmingCharacters(in: .whitespacesAndNewlines)
        let rating = omdb?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !debrid.isEmpty else { return false }
        store.set(debrid, for: Self.allDebrid)
        store.set(rating, for: Self.omdb)
        guard store.string(for: Self.allDebrid) == debrid,
              store.string(for: Self.omdb) == ((rating?.isEmpty ?? true) ? nil : rating) else {
            clearCredentials()
            return false
        }
        let stamp = String(now().timeIntervalSince1970)
        store.set(stamp, for: Self.receipt)
        guard store.string(for: Self.receipt) == stamp else { clearCredentials(); return false }
        return true
    }

    public func allDebridKey() -> String? { credential(Self.allDebrid) }
    public func omdbKey() -> String? { credential(Self.omdb) }

    private func credential(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard case .active = check() else { return nil }
        return store.string(for: key)
    }

    private func check() -> Status {
        if store.string(for: Self.expired) != nil {
            clearCredentials()
            return .expired
        }
        guard let receipt = store.string(for: Self.receipt) else { return .notStarted }
        if let stamp = Double(receipt), stamp.isFinite {
            let start = Date(timeIntervalSince1970: stamp)
            let end = start.addingTimeInterval(Self.duration)
            let current = now()
            if current >= start && current < end { return .active(until: end) }
            // Mark permanently expired before cleanup; a subsequent clock change cannot revive it.
            store.set("1", for: Self.expired)
        }
        clearCredentials()
        return .expired
    }

    private func clearCredentials() {
        for key in [Self.allDebrid, Self.omdb] {
            if store.string(for: key) != nil { store.set(nil, for: key) }
        }
    }
}
