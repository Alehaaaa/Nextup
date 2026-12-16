import SwiftUI
import NextupKit

/// Play, Watchlist and Download beside each other, and what each of them starts.
extension TitleDetailView {
    /// The TV app's row: a white Play (or Resume S1E3) capsule, then untinted glass circles for
    /// Watchlist, Download and the trailer. Favorites, Random and the rest live in the ⋯ menu.
    var actions: some View {
        #if os(iOS)
        let spacing = 10 * HeroScale.factor(for: headerViewport)
        #else
        let spacing = 10 * HeroScale.factor(for: CGSize(width: viewportWidth, height: viewportHeight))
        #endif
        return GlassEffectContainer(spacing: spacing) {
            HStack(spacing: spacing) {
                Button { playPrimary() } label: {
                    Label {
                        Text(primaryLabel.title) + Text(primaryLabel.code.map { " \($0)" } ?? "")
                    } icon: {
                        Image(systemName: "play.fill")
                    }
                    .heroFont(.headline)
                    .lineLimit(1)
                    .heroPlayLabel()
                }
                .heroPlayStyle()
                .controlSize(.large)
                #if os(iOS)
                .disabled(!arriving && item.imdbID == nil && model.localPlaybackURL(for: primaryTarget) == nil)
                #else
                .disabled(item.imdbID == nil && model.localPlaybackURL(for: primaryTarget) == nil)
                #endif

                actionButton(model.isOnWatchlist(item) ? "Remove from Watchlist" : "Add to Watchlist",
                             symbol: model.isOnWatchlist(item) ? "checkmark" : "plus") {
                    model.toggleWatchlist(item)
                }
                downloadButton
                if detail?.trailerYouTubeKey != nil, !arriving {
                    actionButton("Watch Trailer", symbol: "film") { playTrailer() }
                        .disabled(loadingTrailer)
                        .transition(.opacity)
                }
            }
        }
    }

    private var spotlightArriving: Bool {
        #if os(iOS)
        arriving && spotlightHandoff != nil
        #else
        false
        #endif
    }

    var movieDownload: DownloadRecord? { model.downloads.record(for: item.id) }

    /// This show's episodes still arriving.
    var activeEpisodeDownloads: [DownloadRecord] {
        model.downloads.downloadedEpisodes(of: item).filter { $0.state != .finished }
    }

    @ViewBuilder
    var downloadButton: some View {
        if item.kind == .movie {
            switch spotlightArriving ? nil : movieDownload?.state {
            case .finished?:
                // Tap to remove the file, after confirming.
                actionButton("Downloaded", symbol: "arrow.down.circle.fill") { confirmingDeleteDownload = true }
                    .confirmationDialog("Delete the downloaded copy of \(item.title)?", isPresented: $confirmingDeleteDownload,
                                        titleVisibility: .visible) {
                        Button("Delete Download", role: .destructive) { model.downloads.delete(item.id) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(Format.bytes(movieDownload?.totalBytes).map { "This frees \($0). You can download it again later." }
                             ?? "You can download it again later.")
                    }
            case nil:
                actionButton(spotlightArriving ? "Details" : "Download", symbol: arriving ? "info" : "arrow.down.circle") { download(SourceTarget(item: item, intent: .download)) }
            case let state?:
                // A ring fills around the icon as the file arrives; tap pauses or resumes.
                let record = movieDownload!
                dialButton(fraction: record.fraction, running: state == .downloading || state == .queued) {
                    if state == .downloading || state == .queued { model.downloads.pause(record.id) } else { model.resumeDownload(record.id) }
                }
            }
        } else if !spotlightArriving && !activeEpisodeDownloads.isEmpty {
            let active = activeEpisodeDownloads
            let running = active.contains { $0.state == .downloading || $0.state == .queued }
            dialButton(fraction: active.count == 1 ? active[0].fraction : active.combinedFraction, running: running) {
                for record in active {
                    if running { if record.state == .downloading || record.state == .queued { model.downloads.pause(record.id) } }
                    else { model.resumeDownload(record.id) }
                }
            }
        } else {
            actionButton(spotlightArriving ? "Details" : seriesDownloadTitle, symbol: arriving ? "info" : "arrow.down.circle") { downloadSeries() }
                .disabled(!spotlightArriving && episodes.isEmpty)
        }
    }

    /// The download button while something downloads: the icon becomes a filling ring.
    func dialButton(fraction: Double, running: Bool, action: @escaping () -> Void) -> some View {
        let percent = "\(Int((fraction * 100).rounded(.down)))%"
        return Button(action: action) {
            DownloadDial(fraction: fraction, paused: !running)
                .heroFont(.headline)
                .heroFrame(width: 40, height: 40)
                .contentShape(.circle)
        }
        .heroCircleStyle()
        .help(running ? "Downloading \(percent)" : "Paused \(percent)")
        .accessibilityLabel(running ? "Pause download, \(percent)" : "Resume download, \(percent)")
    }

    var seriesDownloadTitle: String {
        switch model.preferences.seriesDownload {
        case .episode: return "Download Episode"
        case .next: return "Download Next \(model.preferences.nextEpisodeCount)"
        case .season: return "Download Season \(season)"
        }
    }

    /// The Download setting: open the sources sheet, or take the best source straight away.
    func download(_ target: SourceTarget) {
        var target = target
        target.intent = .download
        guard model.preferences.downloadMode == .automatic else {
            sourceTarget = target
            return
        }
        let label = target.season.flatMap { s in target.episode.map { Episode.formatCode(season: s, episode: $0) } } ?? item.title
        downloadMessage = "Finding the best source for \(label)…"
        Task {
            let ok = await model.downloadAutomatically(target)
            downloadMessage = ok ? "Downloading \(label)." : "No source for \(label) could be opened. Try choosing one."
        }
    }

    /// The episode Play would start: where Continue Watching is, else the first one shown.
    var currentEpisode: Episode? {
        if let next = nextUp {
            if let match = episodes.first(where: { $0.season == next.season && $0.number == next.episode }) { return match }
            if next.season == season { return nil }
        }
        return episodes.first
    }

    /// One episode, the next few, or the whole season, as set in Settings → Downloads.
    func downloadSeries() {
        let item = self.item
        switch model.preferences.seriesDownload {
        case .episode:
            guard let episode = currentEpisode ?? episodes.first else { return }
            download(SourceTarget(item: item, season: episode.season, episode: episode.number, episodeTitle: episode.title))
        case .next:
            guard let first = currentEpisode ?? episodes.first else { return }
            let count = model.preferences.nextEpisodeCount
            downloadMessage = "Finding sources for \(count) episodes…"
            Task {
                var list = [first]
                while list.count < count, let last = list.last,
                      let next = await model.nextEpisode(after: item, season: last.season, episode: last.number) {
                    list.append(next)
                }
                let started = await model.downloadEpisodes(item: item, episodes: list)
                downloadMessage = started == 0 ? "No episodes could be queued." : "Downloading \(started) of \(list.count) episodes."
            }
        case .season:
            let list = episodes
            downloadMessage = "Finding sources for \(list.count) episodes…"
            Task {
                let started = await model.downloadEpisodes(item: item, episodes: list)
                downloadMessage = started == 0 ? "No episodes could be queued." : "Downloading \(started) of \(list.count) episodes."
            }
        }
    }

    func actionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { HeroIcon(systemName: symbol) }
            .heroCircleStyle()
            .help(title)
            .accessibilityLabel(title)
    }

    func playRandom() {
        guard let episode = episodes.randomElement() else { return }
        openSources(for: episode)
    }

    var primaryLabel: (title: String, code: String?) {
        if arriving { return ("Play", nil) }
        if prefersFocusedPlayback, let episode = focusedEpisode {
            let position = model.progress.position(for: item, season: episode.season, episode: episode.number)
            return ((position ?? 0) > 0 ? "Resume" : "Play", Episode.formatCode(season: episode.season, episode: episode.number))
        }
        if let next = nextUp {
            return (next.resume ? "Resume" : "Next", Episode.formatCode(season: next.season, episode: next.episode))
        }
        if item.kind == .series { return ("Play", "S01E01") }
        if let entry = resumeEntry, !entry.isFinished { return ("Resume", nil) }
        return model.isMovieWatched(item) ? ("Play Again", nil) : ("Play", nil)
    }

    func playPrimary() { open(primaryTarget) }

    /// What Play opens: the movie, or the episode to resume or start with.
    var primaryTarget: SourceTarget {
        guard item.kind == .series else { return SourceTarget(item: item) }
        if prefersFocusedPlayback, let episode = focusedEpisode {
            let title = episodes.first { $0.id == episode.id }?.title ?? episode.title
            return SourceTarget(item: item, season: episode.season, episode: episode.number, episodeTitle: title)
        }
        if let next = nextUp {
            let title = episodes.first { $0.season == next.season && $0.number == next.episode }?.title
            return SourceTarget(item: item, season: next.season, episode: next.episode, episodeTitle: title)
        }
        let first = episodes.first
        return SourceTarget(item: item, season: first?.season ?? 1, episode: first?.number ?? 1, episodeTitle: first?.title)
    }

    /// Play follows the Play setting (see `AppModel.startPlayback`); anything else opens the sources sheet.
    func open(_ target: SourceTarget) {
        guard target.intent == .play else { sourceTarget = target; return }
        model.startPlayback(target, logoURL: detail?.logoURL, play: play) { target, failed in
            if failed { downloadMessage = "No source opened by itself. Pick one below." }
            sourceTarget = target
        }
    }
}
