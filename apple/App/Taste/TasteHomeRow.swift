#if os(macOS)
import SwiftUI
import NextupKit

struct TasteHomeRow: View {
    let items: [MediaItem]
    @Environment(AppModel.self) private var model

    var body: some View {
        PosterRail(title: "Hidden Gems for You", items: items, seeAll: nil) { item in
            NavigationLink(value: item) {
                if model.preferences.landscapeCards {
                    WideCard(item: item, caption: Format.yearAndRating(item), showsTitle: !model.preferences.hideCardTitles)
                } else {
                    PosterCard(item: item, caption: Format.yearAndRating(item), showsTitle: !model.preferences.hideCardTitles)
                }
            }
            .buttonStyle(.plain)
            .titleContextMenu(for: item) { TitleContextMenu(item: item) }
        }
        .padding(.bottom, 30)
    }
}
#endif
