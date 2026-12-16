import Foundation
import NextupKit

extension AppModel {
    func manualHistoryAccount(for tracker: HistoryTracker) -> String? {
        switch tracker {
        case .trakt: trakt.manualHistoryAccountKey
        case .simkl: simkl.manualHistoryAccountKey
        }
    }

    func enqueueManualHistory(_ watched: Bool, item: MediaItem, episodes: [(season: Int, episode: Int)], at: Date) {
        guard !WatchedHistory.keys(item).isEmpty else { return }
        let targets: [(Int?, Int?)] = item.kind == .movie
            ? [(nil, nil)]
            : episodes.filter { $0.season >= 0 && $0.episode > 0 }.map { ($0.season, $0.episode) }
        guard !targets.isEmpty else { return }
        var pending = manualHistoryPending
        if !watched, item.kind == .movie, let account = manualHistoryAccount(for: .simkl) {
            pending = ManualHistoryEdit.cancellingSimklMovieAdd(pending, item: item, account: account)
        }
        let edits = HistoryTracker.allCases.flatMap { tracker -> [ManualHistoryEdit] in
            guard let account = manualHistoryAccount(for: tracker) else { return [] }
            // Simkl's movie removal endpoint also deletes its watchlist entry.
            // A local Unwatch is not permission to remove it from that library.
            guard tracker != .simkl || item.kind != .movie || watched else { return [] }
            return targets.map {
                ManualHistoryEdit(tracker: tracker, account: account, item: item, season: $0.0, episode: $0.1,
                                  watched: watched, at: at)
            }
        }
        guard !edits.isEmpty || pending != manualHistoryPending else { return }
        manualHistoryPending = ManualHistoryEdit.merging(pending, edits)
        saveManualHistory()
        scheduleManualHistory()
    }

    func saveManualHistory() {
        do {
            if manualHistoryLoadFailed {
                manualHistoryPending = ManualHistoryEdit.merging(try manualHistoryStore.load(), manualHistoryPending)
                manualHistoryLoadFailed = false
            }
            try manualHistoryStore.save(manualHistoryPending)
            manualHistoryStorageFailed = false
        } catch {
            manualHistoryStorageFailed = true
            Log.error("Couldn’t save pending history edits: \(Log.describe(error))", "trackers")
        }
    }

    func manualHistoryStatus(for tracker: HistoryTracker) -> (count: Int, held: Int, blocked: Bool) {
        let account = manualHistoryAccount(for: tracker)
        let rows = manualHistoryPending.filter { $0.tracker == tracker }
        let count = rows.count { $0.account == account }
        return (count, rows.count - count, manualHistoryBlocked.contains(tracker))
    }

    /// Keep a predictable quiet window; new edits must not be sent mid-selection.
    func scheduleManualHistory(after delay: Duration = .seconds(3), retryBlocked: Bool = false) {
        if retryBlocked { manualHistoryBlocked.removeAll() }
        guard !manualHistoryPending.isEmpty || manualHistoryStorageFailed else { return }
        manualHistoryTimer?.cancel()
        manualHistoryTimer = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self else { return }
            self.manualHistoryTimer = nil
            await self.flushManualHistory()
        }
    }

    private func flushManualHistory() async {
        guard !manualHistorySending else { return }
        if manualHistoryStorageFailed {
            saveManualHistory()
            guard !manualHistoryStorageFailed else {
                scheduleManualHistory(after: .seconds(30))
                return
            }
        }
        manualHistorySending = true
        var retry = false
        var traktChanged = false

        for tracker in HistoryTracker.allCases where !manualHistoryBlocked.contains(tracker) {
            guard let account = manualHistoryAccount(for: tracker) else { continue }
            // One bounded request per direction per tracker, not one request per click.
            for watched in [false, true] {
                let pending = manualHistoryPending.lazy.filter {
                    $0.tracker == tracker && $0.account == account && $0.watched == watched
                }
                let batch = Array(pending.prefix(100))
                guard !batch.isEmpty else { continue }
                do {
                    switch tracker {
                    case .trakt: try await trakt.sendManualHistory(batch, watched: watched, account: account)
                    case .simkl: try await simkl.sendManualHistory(batch, watched: watched, account: account)
                    }
                    // If the user edited an episode during the request, that new edit has a
                    // different id and must remain queued.
                    let sent = Set(batch.map(\.id))
                    manualHistoryPending.removeAll { sent.contains($0.id) }
                    saveManualHistory()
                    if tracker == .trakt { traktChanged = true }
                } catch HistoryBatchError.connectionChanged {
                    break
                } catch {
                    if case HTTPError.status(let status, _) = error,
                       (400..<500).contains(status), ![408, 425, 429].contains(status) {
                        manualHistoryBlocked.insert(tracker)
                    } else if error is HistoryBatchError || error is TraktAuthorizationError {
                        // A partial/unknown acknowledgement is not success; avoid blindly duplicating writes.
                        manualHistoryBlocked.insert(tracker)
                    } else {
                        retry = true
                    }
                    Log.error("Pending \(tracker.rawValue) history: \(Log.describe(error))", "trackers")
                    break
                }
            }
        }
        manualHistorySending = false
        if traktChanged { historyCheckedAt = nil; upNextCache = nil }

        let canSendMore = manualHistoryPending.contains {
            !manualHistoryBlocked.contains($0.tracker) && manualHistoryAccount(for: $0.tracker) == $0.account
        }
        if retry || manualHistoryStorageFailed {
            manualHistoryRetry = min(manualHistoryRetry + 1, 6)
            let seconds = min(300, 5 * (1 << manualHistoryRetry))
            scheduleManualHistory(after: .seconds(seconds))
        } else {
            manualHistoryRetry = 0
            if canSendMore, manualHistoryTimer == nil { scheduleManualHistory() }
        }
    }
}
