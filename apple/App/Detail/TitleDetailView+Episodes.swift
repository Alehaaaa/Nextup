import SwiftUI
import NextupKit

struct SeasonEpisodeKey: Hashable {
    let tmdbID: Int
    let season: Int
}

private struct SeasonRailRequest: Hashable {
    let key: SeasonEpisodeKey?
    let season: Int
    let firstAddonEpisode: String?
    let attempt: Int
}

/// The show's downloaded episodes and the season rail, with each episode's menu.
extension TitleDetailView {
    func downloadRecord(for episode: Episode) -> DownloadRecord? {
        model.downloads.record(for: item.playbackKey(season: episode.season, episode: episode.number))
    }

    /// Every episode of this show on the device or on its way, in order.
    var downloadedEpisodes: [DownloadRecord] {
        model.downloads.downloadedEpisodes(of: item)
            .sorted { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }
    }

    var downloadedSeasonsKey: [Int] {
        Array(Set(downloadedEpisodes.compactMap(\.season))).sorted()
    }

    /// Stills and synopses for the downloaded episodes (from the cache when offline).
    func loadDownloadedEpisodeInfo() async {
        for season in downloadedSeasonsKey where !downloadedEpisodeInfo.keys.contains(where: { $0.hasPrefix("S\(season)E") }) {
            for episode in await model.episodes(of: item, season: season) ?? [] {
                downloadedEpisodeInfo[episode.id] = episode
            }
        }
    }

    func episode(for record: DownloadRecord) -> Episode {
        let season = record.season ?? 1, number = record.episode ?? 1
        if let known = downloadedEpisodeInfo["S\(season)E\(number)"] ?? episodes.first(where: { $0.season == season && $0.number == number }) {
            return known
        }
        return Episode(season: season, number: number, title: record.episodeTitle ?? "Episode \(number)")
    }

    /// The show's episodes on this device, above the season rail; they play offline.
    @ViewBuilder
    var downloadedSection: some View {
        let records = downloadedEpisodes
        let keep = model.downloads.autoDownloadCount(for: item.id)
        if !records.isEmpty || keep > 0 {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Downloaded").font(.headline)
                    Spacer()
                    Menu {
                        AutoDownloadPicker(item: item, inline: true)
                    } label: {
                        Text(keep > 0 ? "Auto: \(AutoDownloadPicker.title(keep))" : "Auto-Download Off")
                            .font(.subheadline)
                    }
                    .fixedSize()
                }
                .padding(.horizontal, Theme.gutter)
                if records.isEmpty {
                    Text("The next \(keep == 1 ? "episode" : "\(keep) episodes") will download when a source is found.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal, Theme.gutter)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(records) { record in
                                let saved = self.episode(for: record)
                                Button { openSources(for: saved) } label: {
                                    EpisodeCard(episode: saved, progress: progress(for: saved), watched: isWatched(saved),
                                                hidesSpoilers: hidesSpoilers(saved),
                                                width: isCompact ? 220 : 300, download: record, showsSeason: true,
                                                showBackdropURL: item.backdropURL)
                                }
                                .buttonStyle(.plain)
                                .contextMenu { episodeMenu(saved) }
                            }
                        }
                        .padding(.horizontal, Theme.gutter)
                        .scrollTargetLayout()
                    }
                    .scrollClipDisabled()
                    .scrollTargetBehavior(.viewAligned)
                }
            }
        }
    }

    /// Season menu, then an episode rail (the same on iPhone, iPad and Mac).
    @ViewBuilder
    var episodesSection: some View {
        let key = episodeKey(for: season)
        let request = SeasonRailRequest(key: key, season: season,
                                        firstAddonEpisode: key == nil ? episodes.first?.id : nil,
                                        attempt: episodeLoadAttempt)
        VStack(alignment: .leading, spacing: 12) {
            seasonMenu.padding(.horizontal, Theme.gutter)

            if let key, failedEpisodeRequest == key, seasonEpisodes[key] == nil {
                Button {
                    failedEpisodeRequest = nil
                    episodeLoadAttempt += 1
                } label: {
                    Label("Couldn’t load episodes. Retry", systemImage: "arrow.clockwise")
                        .font(.subheadline)
                }
                .padding(.horizontal, Theme.gutter)
            }
            if let key, seasonEpisodes[key] == nil, episodes.isEmpty, failedEpisodeRequest != key {
                LoadingCardRail(width: isCompact ? 260 : 300, aspect: Theme.wideAspect,
                                descriptionLines: 4, spacing: 20)
            } else if !episodes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 20) {
                        ForEach(episodes) { episode in
                            Button { openSources(for: episode) } label: {
                                EpisodeCard(episode: episode, progress: progress(for: episode), watched: isWatched(episode),
                                            hidesSpoilers: hidesSpoilers(episode),
                                            width: isCompact ? 260 : 300, download: downloadRecord(for: episode),
                                            showBackdropURL: item.backdropURL)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { episodeMenu(episode) }
                        }
                    }
                    .scrollTargetLayout()
                }
                // Margins rather than padding, so a card scrolled to lines up with the season row.
                .contentMargins(.horizontal, Theme.gutter, for: .scrollContent)
                .scrollClipDisabled()
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $episodeScroll, anchor: .leading)
                .id(season)
            }
        }
        .task(id: request) { await loadEpisodes(request) }
    }

    /// The season row; holding (or right-clicking) a season has its Play, Mark and Download options.
    var seasonMenu: some View {
        seasonPicker.frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The TV app's season row: every season as a capsule, the chosen one filled.
    @ViewBuilder
    var seasonPicker: some View {
        let numbers = seasonNumbers
        if numbers.count > 1 {
            // The handoff can preselect a season, or metadata can resolve it after entry.
            // After a tap, leave the horizontal offset wherever the user had it.
            let entryTarget = !didChooseSeason && numbers.contains(season) ? season : nil
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(numbers, id: \.self) { number in
                        let selected = number == season
                        Button {
                            didChooseSeason = true
                            selectEpisodeSeason(number)
                        } label: {
                            Text(number == 0 ? "Specials" : "Season \(number)")
                                .font(.headline)
                                .padding(.horizontal, selected ? 4 : 12)
                                .padding(.vertical, selected ? 0 : 6)
                        }
                        .modifier(SeasonPillStyle(selected: selected))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .contextMenu { seasonMenuItems(number) }
                    }
                }
                .padding(.vertical, 2)
                .scrollTargetLayout()
            }
            .scrollClipDisabled()
            .scrollPosition(id: $seasonPickerScroll, anchor: .center)
            .onChange(of: entryTarget, initial: true) { _, target in
                if let target { seasonPickerScroll = target }
            }
            .animation(.smooth, value: season)
        } else {
            Text(season == 0 ? "Specials" : "Season \(season)").font(.title3.bold())
                .contextMenu { seasonMenuItems(season) }
        }
    }

    /// A season's menu: right-click or hold its button.
    @ViewBuilder
    func seasonMenuItems(_ number: Int) -> some View {
        let name = number == 0 ? "Specials" : "Season"
        let shown = number == season ? episodes : []
        let seen = shown.isEmpty ? model.watchedCount(of: item, season: number) : shown.count(where: isWatched)
        let total = shown.isEmpty ? (detail?.seasons.first { $0.number == number }?.episodeCount ?? 0) : shown.count
        Button { playSeason(number) } label: { Label("Play \(name) from the Start", systemImage: "play") }
        Section {
            if total == 0 || seen < total {
                Button { markSeasons(true, [number]) } label: { Label("Mark \(name) as Watched", systemImage: "checkmark.circle") }
            }
            if seen > 0 {
                Button { markSeasons(false, [number]) } label: { Label("Mark \(name) as Unwatched", systemImage: "eye.slash") }
            }
            let upToHere = seasonNumbers.filter { $0 > 0 && $0 <= number }
            if upToHere.count > 1 {
                Button { markSeasons(true, upToHere) } label: {
                    Label("Mark Watched Up to Season \(number)", systemImage: "checkmark.circle.badge.plus")
                }
            }
        }
        Button { downloadSeason(number) } label: { Label("Download \(name)", systemImage: "arrow.down.circle") }
    }

    private func markSeasons(_ watched: Bool, _ seasons: [Int]) {
        model.queueManualWatchEdit {
            if await !model.setSeasonsWatched(watched, item: item, seasons: seasons) {
                downloadMessage = "The episode list couldn't be loaded, so not everything was marked. Try again."
            }
        }
    }

    private func playSeason(_ number: Int) {
        Task {
            guard let first = await model.episodes(of: item, season: number)?.min(by: { $0.number < $1.number }) else { return }
            openSources(for: first)
        }
    }

    private func downloadSeason(_ number: Int) {
        let item = self.item
        Task {
            let list = (await model.episodes(of: item, season: number) ?? []).filter { ($0.airDate ?? .distantPast) <= Date() }
            downloadMessage = "Finding sources for \(list.count) episodes…"
            let started = await model.downloadEpisodes(item: item, episodes: list)
            downloadMessage = started == 0 ? "No episodes could be queued." : "Downloading \(started) of \(list.count) episodes."
        }
    }

    func episodeDetailsMetadata(for episode: Episode) -> Episode {
        let candidates = [
            episodes(for: episode.season).first { $0.number == episode.number },
            downloadedEpisodeInfo[episode.id],
            addonEpisodes.first { $0.season == episode.season && $0.number == episode.number },
        ].compactMap { $0 }
        return EpisodeDetailsMetadata.complete(episode, from: candidates)
    }

    @ViewBuilder
    func episodeMenu(_ episode: Episode) -> some View {
        Button { episodeDetailsTarget = episode } label: {
            Label("Episode Details", systemImage: "text.alignleft")
        }
        Button { openSources(for: episode) } label: { Label("Play", systemImage: "play") }
        if model.preferences.playMode == .automatic {
            Button {
                sourceTarget = SourceTarget(item: item, season: episode.season, episode: episode.number, episodeTitle: episode.title)
            } label: { Label("Choose Source…", systemImage: "list.bullet") }
        }
        if let record = downloadRecord(for: episode) {
            switch record.state {
            case .finished:
                Button {} label: { Label("Downloaded", systemImage: "arrow.down.circle.fill") }
                    .disabled(true)
                if record.automatic == true {
                    Button { model.downloads.keepDownload(record.id) } label: {
                        Label("Keep Download", systemImage: "pin")
                    }
                }
            case .downloading, .queued:
                Button { model.downloads.pause(record.id) } label: { Label("Pause Download", systemImage: "pause") }
            case .paused, .failed:
                Button { model.resumeDownload(record.id) } label: {
                    Label(record.state == .failed ? "Retry Download" : "Resume Download", systemImage: "arrow.clockwise")
                }
            }
            Button(role: .destructive) { model.downloads.delete(record.id) } label: {
                Label(record.state == .finished ? "Delete Download" : "Cancel Download", systemImage: "trash")
            }
        } else {
            Button {
                download(SourceTarget(item: item, season: episode.season, episode: episode.number, episodeTitle: episode.title))
            } label: { Label("Download", systemImage: "arrow.down.circle") }
            Button { openSources(for: episode, intent: .download) } label: { Label("Download From…", systemImage: "list.bullet") }
        }
        if hidesSpoilers(episode) {
            Button { withAnimation(.smooth) { _ = revealedSpoilers.insert(episode.id) } } label: {
                Label("Show Spoilers", systemImage: "eye")
            }
        } else if revealedSpoilers.contains(episode.id) {
            Button { withAnimation(.smooth) { _ = revealedSpoilers.remove(episode.id) } } label: {
                Label("Hide Spoilers", systemImage: "eye.slash")
            }
        }
        if isWatched(episode) {
            Button { model.queueManualWatchEdit { model.setWatched(false, item: item, season: episode.season, episodes: [episode.number]) } } label: {
                Label("Mark as Unwatched", systemImage: "eye.slash")
            }
        } else {
            Button { model.queueManualWatchEdit { model.markWatched(item, season: episode.season, episode: episode.number) } } label: {
                Label("Mark as Watched", systemImage: "checkmark.circle")
            }
            // Everything up to here, for catching up on a show watched elsewhere.
            let earlier = episodes.filter { $0.season == episode.season && $0.number <= episode.number }.map(\.number)
            if earlier.count > 1 {
                Button { model.queueManualWatchEdit { model.setWatched(true, item: item, season: episode.season, episodes: earlier) } } label: {
                    Label("Mark Watched Up to Here", systemImage: "checkmark.circle.badge.plus")
                }
            }
        }
    }

    func openSources(for episode: Episode, intent: SourceIntent = .play) {
        open(SourceTarget(item: item, season: episode.season, episode: episode.number, episodeTitle: episode.title, intent: intent))
    }

    /// Hide Spoilers applies, and Show Spoilers hasn't been chosen for this episode.
    func hidesSpoilers(_ episode: Episode) -> Bool {
        !revealedSpoilers.contains(episode.id) && model.hidesSpoilers(item, season: episode.season, episode: episode.number)
    }

    /// Finished, or before the episode Continue Watching is on.
    func isWatched(_ episode: Episode) -> Bool {
        model.isEpisodeWatched(item, season: episode.season, episode: episode.number)
    }

    func progress(for episode: Episode) -> Double? {
        guard let position = model.resumePosition(for: item, season: episode.season, episode: episode.number), let runtime = episode.runtimeMinutes, runtime > 0 else { return nil }
        return min(1, position / Double(runtime * 60))
    }

    func episodeKey(for number: Int) -> SeasonEpisodeKey? {
        guard detail?.seasons.isEmpty == false, let id = item.tmdbID else { return nil }
        return SeasonEpisodeKey(tmdbID: id, season: number)
    }

    func episodeForPlayback(season: Int, episode: Int) -> Episode? {
        episodes(for: season).first { $0.number == episode }
    }

    var episodes: [Episode] { episodes(for: season) }

    private func episodes(for number: Int) -> [Episode] {
        var list: [Episode]
        if let key = episodeKey(for: number) { list = seasonEpisodes[key] ?? [] }
        else { list = addonEpisodes.filter { $0.season == number } }
        guard let focusedEpisode, focusedEpisode.season == number else { return list }
        if let index = list.firstIndex(where: { $0.number == focusedEpisode.number }) {
            // Trakt’s exact airtime is more precise than a date-only episode record.
            if let airDate = focusedEpisode.airDate { list[index].airDate = airDate }
            if list[index].title.isEmpty { list[index].title = focusedEpisode.title }
        } else {
            list.append(focusedEpisode)
            list.sort { $0.number < $1.number }
        }
        return list
    }

    func selectEpisodeSeason(_ number: Int) {
        guard number != season else { return }
        failedEpisodeRequest = nil
        episodeScroll = scrollTarget(for: number)
        season = number
    }

    private func loadEpisodes(_ request: SeasonRailRequest) async {
        guard !Task.isCancelled, season == request.season, episodeKey(for: season) == request.key else { return }
        if let key = request.key, seasonEpisodes[key] == nil {
            do {
                let found = try await model.tmdb.season(tmdbID: key.tmdbID, number: key.season)
                // Cancellation is cooperative; a canceled request may still return valid data.
                guard !Task.isCancelled, season == key.season, episodeKey(for: season) == key else { return }
                seasonEpisodes[key] = found
                failedEpisodeRequest = nil
            } catch {
                guard !Task.isCancelled, season == key.season, episodeKey(for: season) == key else { return }
                failedEpisodeRequest = key
                return
            }
        }
        episodeScroll = scrollTarget(for: request.season)
    }

    /// The next episode leads its season's rail; other seasons start at their first episode.
    private func scrollTarget(for number: Int) -> String? {
        let list = episodes(for: number)
        if let focusedEpisode, focusedEpisode.season == number,
           list.contains(where: { $0.id == focusedEpisode.id }) { return focusedEpisode.id }
        if let next = nextUp, next.season == number,
           let episode = list.first(where: { $0.number == next.episode }) {
            return episode.id
        }
        return list.first?.id
    }
}

/// The chosen season is a white glass capsule; the others are plain, dimmed labels.
private struct SeasonPillStyle: ViewModifier {
    let selected: Bool

    func body(content: Content) -> some View {
        if selected {
            content.heroPlayStyle().controlSize(.large)
        } else {
            content.buttonStyle(.plain).foregroundStyle(.secondary)
        }
    }
}
