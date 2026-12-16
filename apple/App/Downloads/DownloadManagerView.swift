import SwiftUI
import NextupKit

/// The download queue and every file, as a list: the Flutter app's Download Manager.
struct DownloadManagerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.play) private var play
    @State private var newSource: SourceTarget?

    var body: some View {
        let downloads = model.downloads
        List {
            if let hold = downloads.automaticHold {
                Label(hold.message, systemImage: "externaldrive.badge.exclamationmark")
                    .foregroundStyle(.secondary)
            }
            if !downloads.active.isEmpty {
                Section("In Progress") {
                    ForEach(downloads.active) { record in
                        ActiveDownloadRow(record: record)
                            .contextMenu { menu(for: record) }
                            .swipeActions { deleteButton(record) }
                    }
                }
            }
            Section {
                if downloads.library.isEmpty {
                    Text("Movies and episodes you download appear here and play without a connection.")
                        .foregroundStyle(.secondary)
                }
                ForEach(downloads.library) { record in
                    // The same detail page as Home: Play there uses the file on the device.
                    NavigationLink(value: record.item) {
                        DownloadedRow(item: record.item, subtitle: record.season != nil
                                      ? episodesSubtitle(record.item) : Format.bytes(record.totalBytes) ?? "Downloaded")
                    }
                    .contextMenu {
                        if record.season != nil {
                            AutoDownloadPicker(item: record.item)
                            Button(role: .destructive) { downloads.deleteAll(of: record.item) } label: {
                                Label("Delete All Episodes", systemImage: "trash")
                            }
                        } else {
                            menu(for: record)
                        }
                    }
                    .swipeActions {
                        if record.season != nil {
                            Button(role: .destructive) { downloads.deleteAll(of: record.item) } label: {
                                Label("Delete All", systemImage: "trash")
                            }
                        } else {
                            deleteButton(record)
                        }
                    }
                }
            } header: {
                Text("Downloaded")
            } footer: {
                Text(storageLine(downloads))
            }
        }
        .navigationTitle("Download Manager")
        .sheet(item: $newSource) { target in
            SourcesView(target: target) { _ in }.environment(model)
        }
    }

    private func storageLine(_ downloads: DownloadManager) -> String {
        let used = Format.bytes(downloads.usedBytes) ?? "Nothing"
        guard let free = Format.bytes(DownloadManager.availableBytes) else { return "\(used) used." }
        return "\(used) used · \(free) available"
    }

    private func episodesSubtitle(_ item: MediaItem) -> String {
        let count = model.downloads.downloadedEpisodes(of: item).filter { $0.state == .finished }.count
        return count == 1 ? "1 episode" : "\(count) episodes"
    }

    private func playLocal(_ record: DownloadRecord) {
        guard let url = model.downloads.localURL(for: record.id) else { return }
        play?.callAsFunction(PlaybackRequest(url: url, item: record.item, season: record.season, episode: record.episode,
                                             episodeTitle: record.episodeTitle, sourceLabel: "Downloaded"))
    }

    @ViewBuilder
    private func menu(for record: DownloadRecord) -> some View {
        let downloads = model.downloads
        switch record.state {
        case .finished:
            Button { playLocal(record) } label: { Label("Play", systemImage: "play") }
        case .downloading, .queued:
            Button { downloads.pause(record.id) } label: { Label("Pause", systemImage: "pause") }
        case .paused, .failed:
            Button { model.resumeDownload(record.id) } label: {
                Label(record.state == .failed ? "Retry" : "Resume", systemImage: "arrow.clockwise")
            }
            .disabled(downloads.resolving.contains(record.id))
            if record.state == .failed {
                Button {
                    newSource = SourceTarget(item: record.item, season: record.season, episode: record.episode,
                                             episodeTitle: record.episodeTitle, intent: .download)
                } label: {
                    Label("Choose Another Source…", systemImage: "list.bullet")
                }
            }
        }
        Button(role: .destructive) { downloads.delete(record.id) } label: { Label("Delete", systemImage: "trash") }
    }

    private func deleteButton(_ record: DownloadRecord) -> some View {
        Button(role: .destructive) { model.downloads.delete(record.id) } label: { Label("Delete", systemImage: "trash") }
    }
}

private struct ActiveDownloadRow: View {
    @Environment(AppModel.self) private var model
    let record: DownloadRecord

    var body: some View {
        HStack(spacing: 12) {
            ArtworkImage(url: record.item.posterURL)
                .frame(width: 44, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(record.item.title).font(.headline).lineLimit(1)
                if record.season != nil { DownloadEpisodeTitle(record: record).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                ProgressView(value: record.fraction).progressViewStyle(.thin)
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            if model.downloads.resolving.contains(record.id) {
                ProgressView().controlSize(.small).accessibilityLabel("Finding a fresh source")
            } else {
                let running = record.state == .downloading || record.state == .queued
                Button {
                    if running { model.downloads.pause(record.id) } else { model.resumeDownload(record.id) }
                } label: {
                    Label(running ? "Pause" : record.state == .failed ? "Retry" : "Resume",
                          systemImage: running ? "pause.circle" : record.state == .failed ? "arrow.clockwise.circle" : "arrow.down.circle")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .font(.title2)
            }
        }
    }

    private var status: String {
        switch record.state {
        case .failed: return record.error ?? "Failed"
        case .paused: return "Paused"
        case .queued: return "Waiting"
        default:
            let received = Format.bytes(record.receivedBytes) ?? "0 MB"
            guard let total = Format.bytes(record.totalBytes) else { return received }
            return "\(received) of \(total)"
        }
    }
}

private struct DownloadedRow: View {
    let item: MediaItem
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            ArtworkImage(url: item.posterURL)
                .frame(width: 44, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.headline).lineLimit(1)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }
}

/// "S01E02 · Title", with the title blurred while Hide Spoilers covers the episode.
struct DownloadEpisodeTitle: View {
    @Environment(AppModel.self) private var model
    let record: DownloadRecord

    var body: some View {
        if let season = record.season, let episode = record.episode, let title = record.episodeTitle, !title.isEmpty {
            HStack(spacing: 0) {
                Text(Episode.formatCode(season: season, episode: episode) + " · ")
                Text(title).spoilerBlur(model.hidesSpoilers(record.item, season: season, episode: episode))
            }
        } else {
            Text(record.displayTitle)
        }
    }
}
