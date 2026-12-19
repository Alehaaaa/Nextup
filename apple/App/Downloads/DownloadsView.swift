import SwiftUI
import NextupKit

/// The Downloads tab: everything saved to this device as a poster grid with Type and Status
/// filters, like the Flutter app. Shows group their episodes; the full queue is one tap away in
/// the Download Manager.
struct DownloadsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.play) private var play
    @AppStorage("nextup.downloads.type") private var kindFilter: KindFilter = .all
    @AppStorage("nextup.downloads.status") private var status: DownloadStatusFilter = .all

    @Environment(\.isCompactWidth) private var isCompact

    var body: some View {
        #if os(iOS)
        GeometryReader { proxy in downloadsPage(viewportWidth: proxy.size.width) }
        #else
        downloadsPage()
        #endif
    }

    private func downloadsPage(viewportWidth: CGFloat = 0) -> some View {
        let layout = viewportWidth > 2 * Theme.gutter
            ? FittedPosterGrid(availableWidth: viewportWidth - 2 * Theme.gutter, capsCardWidth: !isCompact) : nil
        let allGroups = DownloadGroup.make(from: model.downloads.records)
        let groups = allGroups.filter { kindFilter.includes($0.item.kind) && status.includes($0) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if groups.isEmpty {
                    #if os(iOS)
                    emptyDownloads(hasDownloads: !allGroups.isEmpty)
                        .padding(.top, 40)
                    #else
                    ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                           description: Text(emptyMessage))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                    #endif
                } else {
                    LazyVGrid(columns: layout?.columns ?? Theme.posterGrid, alignment: .leading, spacing: 22) {
                        ForEach(groups) { group in
                            card(group, width: layout?.cardWidth)
                        }
                    }
                    .frame(width: layout?.width)
                    .frame(maxWidth: layout == nil ? nil : .infinity)
                }
                #if os(iOS)
                downloadStorage
                #else
                Text(storageLine)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                #endif
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical)
        }
        .task { await model.syncDownloadsFolder() }
        .refreshable { await model.syncDownloadsFolder() }
        .navigationTitle("Downloads")
        .rootTitle()
        .navigationSubtitle(subtitle(groups.count))
        .toolbar {
            ToolbarItem(placement: .primaryAction) { TypeMenu(selection: $kindFilter) }
            ToolbarItem(placement: .primaryAction) { statusMenu }
            if !model.configuredDebrid.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink(value: AppPage.cloud) {
                        Label("Cloud", systemImage: "cloud")
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                NavigationLink(value: AppPage.downloadManager) {
                    Label("Download Manager", systemImage: "list.bullet")
                }
            }
            SettingsToolbarItem()
        }
    }

    #if os(iOS)
    private func emptyDownloads(hasDownloads: Bool) -> some View {
        ContentUnavailableView {
            Label(hasDownloads ? "No Matching Downloads" : "No Downloads Yet",
                  systemImage: hasDownloads ? "line.3.horizontal.decrease.circle" : "arrow.down.circle")
        } description: {
            Text(hasDownloads ? "Try another filter to see more downloads."
                 : "Download a movie or episode to watch it offline. It’ll appear here.")
                .foregroundStyle(.secondary)
        } actions: {
            if hasDownloads {
                Button("Clear Filters") {
                    kindFilter = .all
                    status = .all
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var downloadStorage: some View {
        VStack(spacing: 8) {
            Text(storageLine)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("In Files, look for the Downloads folder inside Nextup.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
    #endif

    private var emptyMessage: String {
        if kindFilter != .all || status != .all { return "Nothing matches these filters." }
        return "Movies and episodes you download appear here and play without a connection."
    }

    private func subtitle(_ count: Int) -> String {
        #if os(iOS)
        var parts: [String] = count == 0 ? [] : [count == 1 ? String(localized: "1 title") : String(localized: "\(count) titles")]
        #else
        var parts = [count == 1 ? "1 title" : "\(count) titles"]
        #endif
        if kindFilter != .all { parts.append(kindFilter.title) }
        if status != .all { parts.append(status.title) }
        return parts.joined(separator: " · ")
    }

    private var storageLine: String {
        #if os(iOS)
        let used = Format.bytes(model.downloads.usedBytes)
        let free = Format.bytes(DownloadManager.availableBytes)
        switch (used, free) {
        case let (used?, free?): return String(localized: "\(used) used by downloads · \(free) free")
        case let (used?, nil): return String(localized: "\(used) used by downloads")
        case let (nil, free?): return String(localized: "\(free) free on this device")
        case (nil, nil): return String(localized: "No storage used by downloads")
        }
        #else
        let used = Format.bytes(model.downloads.usedBytes) ?? "Nothing"
        guard let free = Format.bytes(DownloadManager.availableBytes) else { return "\(used) used" }
        return "\(used) used · \(free) available"
        #endif
    }

    private var statusMenu: some View {
        ToolbarPickerMenu(title: "Status", systemImage: "line.3.horizontal.decrease.circle", options: DownloadStatusFilter.allCases,
                          selection: $status, isActive: status != .all) { $0.title }
    }

    /// Opens the same detail page as Home (cached, so it works offline); Play and the rest are in
    /// the hold menu.
    /// A file copied in by hand that matched no title has no page, so it plays straight away.
    @ViewBuilder
    private func card(_ group: DownloadGroup, width: CGFloat?) -> some View {
        let sweep = group.sweep
        #if os(iOS)
        let poster = PosterCard(item: group.item, width: width, caption: group.caption,
                                downloadFraction: sweep?.fraction, downloadStatus: sweep?.status,
                                showsRemainingEpisodes: false, wrapsLabels: true)
        #else
        let poster = PosterCard(item: group.item, width: width, caption: group.caption,
                                downloadFraction: sweep?.fraction, downloadStatus: sweep?.status,
                                showsRemainingEpisodes: false)
        #endif
        Group {
            if group.item.imdbID == nil, group.item.tmdbID == nil, !group.isShow, let record = group.finished.first {
                Button { playLocal(record) } label: { poster }
            } else {
                NavigationLink(value: group.item) { poster }
            }
        }
        .buttonStyle(.plain)
        .titleContextMenu(for: group.item) { menu(for: group) }
    }

    @ViewBuilder
    private func menu(for group: DownloadGroup) -> some View {
        let downloads = model.downloads
        if !group.isShow, let record = group.finished.first {
            Button { playLocal(record) } label: { Label("Play", systemImage: "play") }
        }
        ForEach(group.active) { record in
            switch record.state {
            case .downloading, .queued:
                Button { downloads.pause(record.id) } label: {
                    Label(group.isShow ? "Pause \(record.displayTitle)" : "Pause", systemImage: "pause")
                }
            case .paused, .failed:
                Button { model.resumeDownload(record.id) } label: {
                    Label(record.state == .failed ? "Retry" : "Resume", systemImage: "arrow.clockwise")
                }
            case .finished:
                EmptyView()
            }
        }
        if group.item.kind == .series {
            AutoDownloadPicker(item: group.item)
        }
        TitleContextMenu(item: group.item)
        Button(role: .destructive) {
            for record in group.records { downloads.delete(record.id) }
        } label: {
            Label(group.isShow ? "Delete All Episodes" : "Delete", systemImage: "trash")
        }
    }

    private func playLocal(_ record: DownloadRecord) {
        guard let url = model.downloads.localURL(for: record.id) else { return }
        play?.callAsFunction(PlaybackRequest(url: url, item: record.item, season: record.season, episode: record.episode,
                                             episodeTitle: record.episodeTitle, sourceLabel: "Downloaded"))
    }
}

/// The Status filter on Downloads.
enum DownloadStatusFilter: String, CaseIterable, Identifiable {
    case all, downloaded, downloading
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "All"
        case .downloaded: return "Downloaded"
        case .downloading:
            #if os(iOS)
            return String(localized: "Unfinished")
            #else
            return "Downloading"
            #endif
        }
    }

    func includes(_ group: DownloadGroup) -> Bool {
        switch self {
        case .all: return true
        case .downloaded: return !group.finished.isEmpty
        case .downloading: return !group.active.isEmpty
        }
    }
}

/// One title on the Downloads grid: a movie's file, or every episode of a show.
struct DownloadGroup: Identifiable {
    var item: MediaItem
    var records: [DownloadRecord]
    var id: String { item.id }

    var isShow: Bool { records.contains { $0.season != nil } }
    var finished: [DownloadRecord] { records.filter { $0.state == .finished } }
    var active: [DownloadRecord] { records.filter { $0.state != .finished } }

    /// The sweep over the poster while anything of this title is still arriving.
    var sweep: (fraction: Double, status: String?)? {
        let active = self.active
        guard let first = active.first else { return nil }
        guard isShow else { return (first.fraction, first.sweepStatus) }
        if active.count == 1 {
            return (first.fraction, first.sweepStatus ?? first.episodeCode)
        }
        let status = active.allSatisfy { $0.state == .paused } ? "Paused" : "\(active.count) episodes"
        return (active.combinedFraction, status)
    }

    var caption: String {
        if isShow {
            let count = finished.count
            #if os(iOS)
            if count == 0 {
                if active.contains(where: { $0.state == .downloading }) { return String(localized: "Downloading episodes") }
                if active.contains(where: { $0.state == .queued }) { return String(localized: "Episodes queued") }
                if active.contains(where: { $0.state == .paused }) { return String(localized: "Downloads paused") }
                return String(localized: "Download failed")
            }
            #endif
            return count == 1 ? String(localized: "1 episode downloaded")
                              : String(localized: "\(count) episodes downloaded")
        }
        if let record = finished.first { return Format.bytes(record.totalBytes) ?? "Downloaded" }
        guard let record = active.first else { return "" }
        switch record.state {
        case .failed:
            #if os(iOS)
            return String(localized: "Download failed")
            #else
            return "Failed"
            #endif
        case .paused: return "Paused"
        case .queued:
            #if os(iOS)
            return String(localized: "Queued")
            #else
            return "Waiting"
            #endif
        default:
            // The percentage is on the poster; the caption says how much has arrived.
            guard let received = Format.bytes(record.receivedBytes), let total = Format.bytes(record.totalBytes) else { return "Downloading" }
            return "\(received) of \(total)"
        }
    }

    /// Newest first, one entry per title.
    static func make(from records: [DownloadRecord]) -> [DownloadGroup] {
        var order: [String] = []
        var byID: [String: DownloadGroup] = [:]
        for record in records.sorted(by: { $0.addedAt > $1.addedAt }) {
            if byID[record.item.id] == nil {
                order.append(record.item.id)
                byID[record.item.id] = DownloadGroup(item: record.item, records: [])
            }
            byID[record.item.id]?.records.append(record)
        }
        return order.compactMap { byID[$0] }
    }
}

/// The Auto-Download submenu for a show: keep its next episodes on the device, counted from where
/// Continue Watching is. Finishing an episode queues the next one.
struct AutoDownloadPicker: View {
    @Environment(AppModel.self) private var model
    let item: MediaItem
    /// The counts straight in the menu it sits in, instead of an "Auto-Download" submenu.
    var inline = false
    static let counts = [0, 1, 2, 3, 5, 10]

    var body: some View {
        let picker = Picker(selection: Binding(get: { model.downloads.autoDownloadCount(for: item.id) },
                                  set: { model.setAutoDownload(item, count: $0) })) {
            ForEach(Self.counts, id: \.self) { count in
                Text(Self.title(count)).tag(count)
            }
        } label: {
            Label("Auto-Download", systemImage: "arrow.down.circle.dotted")
        }
        if inline {
            picker.pickerStyle(.inline)
        } else {
            picker.pickerStyle(.menu)
        }
    }

    static func title(_ count: Int) -> String {
        switch count {
        case 0: return "Off"
        case 1: return "Next Episode"
        default: return "Next \(count) Episodes"
        }
    }
}
