import Foundation

/// Keeps the last successful page visible for the same source, filters and account.
/// A request's identity protects it from older refreshes or pagination finishing late.
public struct BrowseLoadState<Scope: Equatable> {
    public struct Request: Equatable {
        fileprivate let generation: Int
        public let page: Int
        public let offset: Int
    }

    public enum Issue: Equatable { case interrupted, failed }
    public private(set) var scope: Scope?
    public private(set) var items: [MediaItem] = []
    public private(set) var page = 0
    public private(set) var hasMore = true
    public private(set) var issue: Issue?
    private var served = 0
    private var generation = 0
    private var active: Request?
    public var isLoading: Bool { active != nil }

    public init() {}

    public mutating func refresh(for scope: Scope) -> Request {
        if self.scope != scope {
            self.scope = scope
            items = []
            page = 0
            served = 0
            hasMore = true
        }
        issue = nil
        return start(page: 1, offset: 0)
    }

    public mutating func next(for scope: Scope) -> Request? {
        guard self.scope == scope, page > 0, hasMore, active == nil, issue == nil else { return nil }
        return start(page: page + 1, offset: served)
    }

    private mutating func start(page: Int, offset: Int) -> Request {
        generation += 1
        let request = Request(generation: generation, page: page, offset: offset)
        active = request
        return request
    }

    public func owns(_ request: Request) -> Bool { active == request }

    public mutating func complete(_ request: Request, result: BrowsePage) {
        guard owns(request) else { return }
        if request.page == 1 { items = [] }
        var seen = Set(items.map(\.id))
        let fresh = result.items.filter { seen.insert($0.id).inserted }
        items += fresh
        served = request.offset + result.items.count
        page = request.page
        hasMore = result.hasMore && !fresh.isEmpty
        issue = nil
        active = nil
    }

    public mutating func fail(_ request: Request, error: Error, taskCancelled: Bool = false) {
        guard owns(request) else { return }
        active = nil
        let ns = error as NSError
        let cancelled = taskCancelled || error is CancellationError ||
            (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled)
        // A cancelled refresh of a populated list is not a user-visible error.
        issue = cancelled ? (page == 0 ? .interrupted : nil) : .failed
    }
}
