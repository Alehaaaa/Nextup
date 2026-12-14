import SwiftUI
import NextupKit

/// The full text for a card, using only metadata the title already has in memory.
/// Coordinates must match on both axes because episode numbers repeat each season.
enum EpisodeDetailsMetadata {
    static func complete(_ episode: Episode, from candidates: [Episode]) -> Episode {
        var result = episode
        for candidate in candidates where candidate.season == episode.season && candidate.number == episode.number {
            let current = result.overview.trimmingCharacters(in: .whitespacesAndNewlines)
            let alternative = candidate.overview.trimmingCharacters(in: .whitespacesAndNewlines)
            if !alternative.isEmpty, current.isEmpty ||
                (isTruncated(current) && !isTruncated(alternative) && alternative.count > current.count) {
                result.overview = candidate.overview
            }
            if result.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                result.title == "Episode \(episode.number)" {
                if !candidate.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result.title = candidate.title
                }
            }
            result.stillURL = result.stillURL ?? candidate.stillURL
            result.airDate = result.airDate ?? candidate.airDate
            result.runtimeMinutes = result.runtimeMinutes ?? candidate.runtimeMinutes
        }
        return result
    }

    private static func isTruncated(_ text: String) -> Bool {
        text.hasSuffix("…") || text.hasSuffix("...")
    }
}

/// A separate, scrollable reading surface keeps the horizontal rail compact.
struct EpisodeDetailsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let episode: Episode
    let showTitle: String
    let showBackdropURL: URL?
    let hidesSpoilers: Bool

    @State private var revealInSheet = false

    private var isHidden: Bool { hidesSpoilers && !revealInSheet }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !isHidden, episode.stillURL != nil || showBackdropURL != nil {
                        EpisodeStillImage(still: episode.stillURL, backdrop: showBackdropURL)
                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.corner))
                            .accessibilityHidden(true)
                    }
                    episodeHeading
                    if isHidden {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Episode title, artwork and synopsis are hidden.", systemImage: "eye.slash")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Button("Show Spoilers", systemImage: "eye") { revealInSheet = true }
                                .buttonStyle(.bordered)
                        }
                    } else {
                        let overview = episode.overview.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !overview.isEmpty {
                            Text(overview.readable)
                                .font(.body)
                                .textSelection(.enabled)
                        } else {
                            Text("No synopsis is available for this episode.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: 620, alignment: .leading)
                .padding(Theme.gutter)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Episode Details")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                    #if os(macOS)
                        .keyboardShortcut(.cancelAction)
                    #endif
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 540, minHeight: 340, idealHeight: 580)
        #endif
    }

    private var episodeHeading: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(showTitle) · \(episode.code)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            if !isHidden, !episode.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(episode.title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
            }
            if let date = episode.airDate {
                Label {
                    if date > Date() {
                        Text("Coming \(date.formatted(date: .abbreviated, time: .omitted))")
                    } else {
                        Text(date.formatted(date: .abbreviated, time: .omitted))
                    }
                } icon: {
                    Image(systemName: "calendar").accessibilityHidden(true)
                }
                .font(.subheadline)
            }
            if let runtime = episode.runtimeMinutes, runtime > 0, let formatted = Format.runtime(runtime) {
                Label(formatted, systemImage: "clock")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
