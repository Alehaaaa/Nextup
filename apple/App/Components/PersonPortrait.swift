import SwiftUI
import NextupKit

/// Native press preview on iPhone/iPad and a transient portrait popover on Mac.
struct PersonPortrait: View {
    let ref: TMDBRef
    let fallbackURL: URL?
    var width: CGFloat = 100
    var thumbnailAspect: CGFloat = Theme.posterAspect
    @State private var presenting = false

    var body: some View {
        if let url = ref.imageURL ?? fallbackURL {
            Button { presenting = true } label: {
                thumbnail(url)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Enlarge portrait of \(ref.name)")
            .accessibilityIdentifier("person.portrait.preview")
            #if os(iOS)
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: Theme.corner))
            .contextMenu {
                Button("View Portrait", systemImage: "arrow.up.left.and.arrow.down.right") { presenting = true }
            } preview: {
                heldPreview(url)
            }
            #else
            .simultaneousGesture(LongPressGesture().onEnded { _ in presenting = true })
            .help("View Portrait")
            .popover(isPresented: $presenting, arrowEdge: .trailing) {
                MacPortraitPreview(url: url)
                    .id(url)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(ref.name))
                    .accessibilityAction(.escape) { presenting = false }
                    .onExitCommand { presenting = false }
            }
            #endif
            #if os(iOS)
            .sheet(isPresented: $presenting) {
                NavigationStack {
                    picture(url, fit: true)
                        .frame(maxWidth: 460, maxHeight: 620)
                        .accessibilityLabel(Text(ref.name))
                        .padding()
                        .navigationTitle(ref.name)
                        .inlineTitle()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { presenting = false }
                                    .keyboardShortcut(.cancelAction)
                            }
                        }
                }
            }
            #endif
        } else {
            thumbnail(nil).accessibilityHidden(true)
        }
    }

    #if os(iOS)
    private func heldPreview(_ url: URL) -> some View {
        // The thumbnail normally warms the exact image before long-press. Fit the
        // preview frame to those pixels rather than fitting pixels inside a wider card.
        let loaded = HeroImageStore.shared.image(url) ?? HeroImageStore.shared.preview(url)
        let ratio = loaded.map { CGFloat($0.width) / CGFloat(max(1, $0.height)) } ?? Theme.posterAspect
        let bounded = max(0.5, min(1.25, ratio))
        let width = min(264, 360 * bounded)
        return picture(url, fit: false)
            .frame(width: width, height: width / bounded)
            .clipped()
            .accessibilityLabel(Text(ref.name))
    }
    #endif

    private func thumbnail(_ url: URL?) -> some View {
        picture(url, fit: false)
            .frame(width: width, height: width / thumbnailAspect)
            .clipShape(RoundedRectangle(cornerRadius: Theme.corner))
    }

    private func picture(_ url: URL?, fit: Bool) -> some View {
        HeroImage(url: url, contentMode: fit ? .fit : .fill) { _ in
            Color.primary.opacity(0.08).overlay {
                Image(systemName: "person.fill").font(.title).foregroundStyle(.secondary)
            }
        }
    }
}


#if os(macOS)
private struct MacPortraitPreview: View {
    let url: URL
    @State private var decoded: CGImage?

    var body: some View {
        let store = HeroImageStore.shared
        let image = decoded ?? store.image(url) ?? store.preview(url)
        let ratio = image.map { CGFloat($0.width) / CGFloat(max(1, $0.height)) } ?? Theme.posterAspect
        let width = min(350, 480 * ratio)
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
            } else {
                Color.primary.opacity(0.08).overlay {
                    Image(systemName: "person.fill").font(.title).foregroundStyle(.secondary)
                }
            }
        }
        // Size the popover to the photo instead of fitting the photo inside a fixed box.
        .frame(width: width, height: width / ratio)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(8)
        .task(id: url) {
            let frame = await store.load(url)
            guard !Task.isCancelled else { return }
            decoded = frame
        }
    }
}
#endif
