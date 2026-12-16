import SwiftUI
import NextupKit

/// Native press preview on iPhone/iPad; a normal sheet is also available to keyboard and pointer users.
struct PersonPortrait: View {
    let ref: TMDBRef
    let fallbackURL: URL?
    var width: CGFloat = 100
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
                picture(url, fit: true)
                    .frame(width: 264, height: 360)
                    .accessibilityLabel(Text(ref.name))
            }
            #else
            .simultaneousGesture(LongPressGesture().onEnded { _ in presenting = true })
            .help("View Portrait")
            #endif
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
                #if os(macOS)
                .frame(width: 450, height: 616)
                #endif
            }
        } else {
            thumbnail(nil).accessibilityHidden(true)
        }
    }

    private func thumbnail(_ url: URL?) -> some View {
        picture(url, fit: false)
            .frame(width: width, height: width / Theme.posterAspect)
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
