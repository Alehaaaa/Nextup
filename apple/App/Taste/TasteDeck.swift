#if os(macOS)
import Foundation
import NextupKit
import Observation

@MainActor @Observable
final class TasteDeck {
    private(set) var progress = TasteJournal()
    private(set) var cards: [TasteCandidate] = []
    private(set) var loading = false
    private(set) var issue: String?
    private var pool: [TasteCandidate] = []
    private var trail: [TasteCandidate] = []
    private var excluded = Set<String>()
    private var previous: (TasteCandidate, TasteVote)?
    private var prior: (TasteJournal, [TasteCandidate], [TasteCandidate], Set<String>, (TasteCandidate, TasteVote)?)?
    private var generation = 0
    private var revision: Int?

    var isPair: Bool { cards.count == 2 }
    var canUndo: Bool { prior != nil && !loading }
    var profile: TasteProfile { progress.profile }

    func begin(_ model: AppModel) async {
        if revision != model.accountsRevision {
            revision = model.accountsRevision
            generation += 1
            loading = false
            progress = TasteJournal.read(model.defaults)
            cards = []; pool = []; trail = []; prior = nil; previous = nil; excluded = Set(progress.notSeen ?? [])
        }
        if cards.isEmpty { await advance(model) }
    }

    func choose(_ candidate: TasteCandidate, _ preference: TasteVote, in model: AppModel,
                incorrectHistory: Bool = false) async {
        guard cards.contains(where: { $0.id == candidate.id }), !loading, revision == model.accountsRevision else { return }
        prior = (progress, cards, trail, excluded, previous)
        if incorrectHistory {
            excluded.formUnion(cards.map(\.id))
            progress.notSeen = Array(excluded.sorted().prefix(400))
            progress.save(in: model)
        } else {
            let votes: [(TasteCandidate, TasteVote)]
            if isPair, preference == .like, let other = cards.first(where: { $0.id != candidate.id }) {
                votes = [(candidate, .pairWinner), (other, .pairOther)]
                previous = (candidate, .pairWinner)
            } else if isPair {
                votes = cards.map { ($0, .skip) }
                previous = nil
            } else {
                votes = [(candidate, preference)]
                previous = (candidate, preference)
            }
            progress.record(votes)
            progress.save(in: model)
        }
        if incorrectHistory { previous = nil }
        trail = Array((trail + cards).suffix(4))
        cards = []
        await advance(model)
    }

    func undo(_ model: AppModel) {
        guard canUndo, let prior, revision == model.accountsRevision else { return }
        pool.insert(contentsOf: cards, at: 0)
        (progress, cards, trail, excluded, previous) = prior
        self.prior = nil
        issue = nil
        progress.save(in: model)
    }

    func editRating(_ item: MediaItem, vote: TasteVote?, in model: AppModel) {
        guard !loading, revision == model.accountsRevision else { return }
        guard progress.profile.editRating(for: item.id, to: vote) else { return }
        progress.anchors.removeAll { $0.isSameTitle(as: item) }
        if let vote, [.like, .love].contains(vote) {
            progress.anchors = Array(([item] + progress.anchors).prefix(12))
        }
        progress.change = UUID()
        prior = nil
        progress.save(in: model)
    }

    func reset(_ model: AppModel) async {
        guard !loading, revision == model.accountsRevision else { return }
        progress = TasteJournal()
        progress.save(in: model)
        model.defaults.remove(TasteJournal.legacyKey)
        model.defaults.remove(TasteHomeShelf.cacheKey)
        cards = []; prior = nil; trail = []; previous = nil; pool = []; excluded = []
        await advance(model)
    }

    func advance(_ model: AppModel, refreshHistory: Bool = false) async {
        guard !loading, cards.isEmpty, revision == model.accountsRevision else { return }
        let current = generation
        loading = true
        issue = nil
        defer { if current == generation { loading = false } }
        if refreshHistory || model.watchedHistory.recentlyWatched(limit: 1).isEmpty {
            await model.refreshWatchedHistory(force: refreshHistory)
        }
        guard valid(model, current) else { return }
        pool.removeAll { profile.hasSeen($0.id) || excluded.contains($0.id) || !model.isTasteWatched($0.item) }
        if pool.count < 2 {
            var accepted = Set(pool.map(\.id))
            let spotlight = model.savedPublicSpotlight()
            var history = model.watchedHistory.recentlyWatched(limit: 1_000).map(\.item)
                .filter { item in
                    (item.kind == .movie || model.isTasteWatched(item)) && !profile.hasSeen(item.id) && !excluded.contains(item.id) &&
                    accepted.insert(item.id).inserted && !spotlight.contains(where: { $0.isSameTitle(as: item) })
                }
            // Sample a spread of the known library, then choose the useful contrast from enriched examples.
            if history.count > 10 {
                let step = max(1, history.count / 9)
                let offset = profile.rounds % step
                history = stride(from: offset, to: history.count, by: step).map { history[$0] }
            }
            let enriched = await TasteCatalog.enrich(Array(history.prefix(8)), with: model.tmdb)
            guard valid(model, current) else { return }
            pool += enriched.filter { model.isTasteWatched($0.item) }
        }
        guard let question = TasteQuestionPicker.deal(pool, profile: profile, after: previous?.0,
                                                       response: previous?.1, recent: trail) else {
            issue = profile.rounds == 0
                ? "Once you have watched titles in Nextup or Trakt, they’ll appear here."
                : "No unrated titles in your current watch history. You can refresh it or come back after watching something new."
            return
        }
        cards = question.cards
        let dealt = Set(cards.map(\.id))
        pool.removeAll { dealt.contains($0.id) }
        if let url = pool.first?.item.posterURL { Task(priority: .utility) { _ = await HeroImageStore.shared.load(url) } }
    }

    private func valid(_ model: AppModel, _ generation: Int) -> Bool {
        !Task.isCancelled && self.generation == generation && revision == model.accountsRevision
    }
}
#endif
