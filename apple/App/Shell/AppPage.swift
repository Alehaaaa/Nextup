import SwiftUI
import NextupKit

/// The pages that aren't a title or a catalog. Every page in a tab opens by value, never with a
/// link to a view, so the tab's path holds all of them and clicking the tab can go back through it.
enum AppPage: Hashable {
    case feature(QuickAccess)
    case collectionFolder(CollectionFolder)
    case homeEditor
    case cloud
    case cloudItem(DebridService, CloudItem)
    case downloadManager
    case playlists
    case tasteMatch
    #if os(iOS)
    case movieDNA
    case universes
    case universe(TMDBRef)
    case orbit
    #endif
}

struct AppPageView: View {
    @Environment(AppModel.self) private var model
    let page: AppPage

    var body: some View {
        switch page {
        case .feature(let feature): feature.destination
        case .collectionFolder(let folder): CollectionFolderView(folder: folder)
        case .homeEditor: HomeEditorView()
        case .cloud: CloudView()
        case .cloudItem(let service, let item):
            if let cloud = DebridFactory.cloud(service, secrets: model.secrets) { CloudItemView(cloud: cloud, item: item) }
        case .downloadManager: DownloadManagerView()
        case .playlists: IPTVPlaylistsView()
        case .tasteMatch: TasteMatchView()
        #if os(iOS)
        case .movieDNA: MovieDNAView()
        case .universes: UniversesView()
        case .universe(let ref): UniverseTimelineView(ref: ref)
        case .orbit: OrbitView()
        #endif
        }
    }
}
