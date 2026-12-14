import SwiftUI
import NextupKit

/// One episode in the TV app's style: the still with its runtime (or time left) on it, then
/// "EPISODE 1", the title, a few lines of synopsis and the air date.
struct EpisodeCard: View {
    let episode: Episode
    var progress: Double?
    var watched: Bool
    /// Hide Spoilers: blur the still, title and synopsis of an episode not watched yet.
    var hidesSpoilers = false
    var width: CGFloat
    var download: DownloadRecord? = nil
    /// "SEASON 1, EPISODE 2" instead of "EPISODE 2", for rails that mix seasons.
    var showsSeason = false
    var showBackdropURL: URL? = nil

    private var isUpcoming: Bool { episode.airDate.map { $0 > Date() } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            still
                .padding(.bottom, 8)
            Text(showsSeason ? "Season \(episode.season), Episode \(episode.number)" : "Episode \(episode.number)")
                .textCase(.uppercase)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(episode.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .spoilerBlur(hidesSpoilers)
            if isUpcoming, let date = episode.airDate {
                Label {
                    Text("Coming \(date.formatted(date: .abbreviated, time: .omitted))")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "calendar").accessibilityHidden(true)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                .padding(.top, 3)
            }
            if !episode.overview.isEmpty {
                Text(episode.overview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(4, reservesSpace: !isUpcoming)
                    .spoilerBlur(hidesSpoilers)
            }
            if !isUpcoming, let date = episode.airDate {
                Text(date.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var still: some View {
        EpisodeStillImage(still: episode.stillURL, backdrop: showBackdropURL)
            .frame(width: width, height: width * 9 / 16)
            // Behind a missing still, which is see-through: blurred alone it came out light grey.
            .background(Color(white: 0.16))
            // Flattened first: while the rows fade in, a still not loaded yet was blurred to white.
            .compositingGroup()
            .spoilerBlur(hidesSpoilers, radius: 24, opaque: true)
            .overlay(alignment: .bottom) {
                // A soft shade so the runtime reads on any still.
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) { runtimeBadge.padding(10) }
            .overlay {
                if let download, download.state != .finished {
                    DownloadSweep(fraction: download.fraction, status: download.sweepStatus, compact: true)
                }
            }
            .overlay(alignment: .topLeading) {
                if download?.state == .finished {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.5))
                        .padding(8)
                        .accessibilityLabel("Downloaded")
                }
            }
            .overlay(alignment: .topTrailing) {
                if watched {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.5))
                        .padding(8)
                        .accessibilityLabel("Watched")
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .opacity(isUpcoming ? 0.55 : 1)
    }

    /// "▶ 42m", or a progress bar and "12m left" once started.
    @ViewBuilder
    private var runtimeBadge: some View {
        let runtime = episode.runtimeMinutes ?? 0
        if let progress, progress > 0, !watched {
            HStack(spacing: 8) {
                ProgressView(value: progress)
                    .progressViewStyle(.thin)
                    .tint(.white)
                    .frame(width: min(90, width * 0.3))
                if runtime > 0 {
                    Text("\(max(1, Int(Double(runtime) * (1 - progress))))m left")
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
        } else if runtime > 0 {
            Label(Format.runtime(runtime) ?? "\(runtime)m", systemImage: "play.fill")
                .labelStyle(.titleAndIcon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
        }
    }
}
