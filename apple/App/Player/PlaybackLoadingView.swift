import SwiftUI
import NextupKit

/// What's about to play, full screen, while a source is found and the stream opens: the title's
/// art, its logo, a spinner and what is happening. Hard to miss, unlike a line of text on the page.
struct PlaybackLoadingView: View {
    let item: MediaItem
    var logoURL: URL?
    var subtitle: String?
    let message: String
    var onCancel: (() -> Void)?

    var body: some View {
        ZStack {
            Color.black
            ArtworkImage(url: item.backdropURL ?? item.posterURL)
                .blur(radius: 2)
                .overlay(Color.black.opacity(0.55))
                .clipped()
            VStack(spacing: 22) {
                Group {
                    if let logoURL {
                        AsyncImage(url: logoURL) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFit()
                            } else {
                                title.opacity(phase.error == nil ? 0 : 1)
                            }
                        }
                        .frame(maxWidth: 420, maxHeight: 140)
                    } else {
                        title
                    }
                }
                .accessibilityLabel(item.title)
                if let subtitle {
                    Text(subtitle).font(.headline).foregroundStyle(.white.opacity(0.85))
                }
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                Text(message)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(40)
            .shadow(color: .black.opacity(0.5), radius: 10)
            if let onCancel {
                VStack {
                    HStack {
                        Button(action: onCancel) {
                            PlayerGlyph(symbol: "xmark", size: PlayerGlyph.barSize, glyph: PlayerGlyph.barGlyph)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityLabel("Cancel")
                        Spacer()
                    }
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.top, 8)
            }
        }
        .ignoresSafeArea()
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }

    private var title: some View {
        Text(item.title).font(.largeTitle.bold()).multilineTextAlignment(.center).lineLimit(2)
    }
}

/// A source being found before the player opens (Play set to Play Best Source).
struct PlaybackPreparation: Equatable {
    var item: MediaItem
    var logoURL: URL?
    var subtitle: String?
    var message = "Finding the best source…"
}
