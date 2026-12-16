#if os(macOS)
import SwiftUI
import AppKit
import NextupKit

/// The Mac Settings window, laid out like System Settings: a sidebar of panes, each a grouped
/// form. Pages inside a pane (a Trakt account, the source filters) push within the pane, with the
/// back button in the window's toolbar. iPhone and iPad keep the single SettingsView list.
struct MacSettingsView: View {
    @State private var pane: SettingsPane? = .connections

    var body: some View {
        NavigationSplitView {
            List(selection: $pane) {
                Section {
                    ForEach([SettingsPane.connections, .sync]) { row($0) }
                }
                Section("App") {
                    ForEach([SettingsPane.playback, .sources, .downloads, .home, .ratings]) { row($0) }
                }
                Section("Content") {
                    ForEach([SettingsPane.addons, .providers]) { row($0) }
                }
                Section {
                    row(.general)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 175, ideal: 200, max: 240)
        } detail: {
            NavigationStack {
                (pane ?? .connections).page
                    // The same title bar on every page: the pane's own title in the toolbar row, as
                    // pages pushed inside it show theirs beside the back button.
                    .toolbarTitleDisplayMode(.inline)
                    .frame(maxWidth: 600)
                    .frame(maxWidth: .infinity)
            }
            // The form is inset but the native toolbar spans the column.
            // Avoid an inset scroll-edge strip behind the full-width title bar.
            .scrollEdgeEffectHidden(true, for: .top)
            // Every page, and every page pushed inside one, is a grouped form like System Settings.
            .formStyle(.grouped)
            .id(pane)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 740, idealWidth: 840, minHeight: 520, idealHeight: 640)
    }

    private func row(_ pane: SettingsPane) -> some View {
        Label {
            Text(pane.title)
        } icon: {
            // Plain monochrome symbols, like Finder's and Music's sidebars.
            Image(systemName: pane.symbol)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.secondary)
        }
        .tag(pane)
    }
}

enum SettingsPane: String, Identifiable, Hashable {
    case connections, sync, playback, sources, downloads, home, ratings, addons, providers, general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .connections: return "Connections"
        case .sync: return "Sync"
        case .playback: return "Playback"
        case .sources: return "Sources & Filters"
        case .downloads: return "Downloads"
        case .home: return "Home"
        case .ratings: return "Ratings"
        case .addons: return "Addons"
        case .providers: return "Providers"
        case .general: return "General"
        }
    }

    var symbol: String {
        switch self {
        case .connections: return "link"
        case .sync: return "arrow.triangle.2.circlepath"
        case .playback: return "play.rectangle"
        case .sources: return "line.3.horizontal.decrease"
        case .downloads: return "arrow.down.circle"
        case .home: return "house"
        case .ratings: return "star"
        case .addons: return "puzzlepiece.extension"
        case .providers: return "magnifyingglass"
        case .general: return "gearshape"
        }
    }

    @MainActor @ViewBuilder
    var page: some View {
        switch self {
        case .connections: ConnectionsSettingsView()
        case .sync: SyncSettingsView()
        case .playback: PlaybackSettingsView()
        case .sources: SourceSettingsView()
        case .downloads: DownloadSettingsView()
        case .home: HomeSettingsView()
        case .ratings: RatingsSettingsView()
        case .addons: Form { AddonsSection() }.formStyle(.grouped).navigationTitle("Addons")
        case .providers: ProvidersSettingsView()
        case .general:
            Form {
                CacheSection()
                #if canImport(Sparkle)
                if MacUpdateChannel.shared != nil { Section { MacUpdateButton() } }
                #endif
                AboutSection()
            }
            .formStyle(.grouped)
            .navigationTitle("General")
        }
    }
}
#endif

#if os(macOS)
enum SettingsWindow {
    static let id = "settings"
}

/// Keep the system-owned SwiftUI Settings scene, but scope its stacking to the
/// Nextup window that opened it. Neither window is made globally floating.
@MainActor
final class SettingsWindowLink: NSObject {
    static let shared = SettingsWindowLink()
    private let mainWindows = NSHashTable<NSWindow>.weakObjects()
    private weak var opener: NSWindow?
    private weak var settingsWindow: NSWindow?

    func registerMain(_ window: NSWindow) {
        mainWindows.add(window)
        // Covers restoration order without making an unrelated window a parent.
        if opener == nil, settingsWindow != nil { _ = selectParent(window) }
    }

    func registerSettings(_ window: NSWindow) {
        settingsWindow = window
        // Settings should not restore as an unattached utility window.
        window.isRestorable = false
        if let opener { attach(window, to: opener) }
        else { _ = selectParent(nil) }
    }

    @discardableResult
    func selectParent(_ requested: NSWindow?) -> Bool {
        let front = [requested, NSApp.keyWindow, NSApp.mainWindow, opener]
            .compactMap { $0 }
            .first { mainWindows.contains($0) }
        guard let parent = front ?? NSApp.orderedWindows.first(where: { mainWindows.contains($0) }) else { return false }
        if opener !== parent {
            if let opener {
                NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: opener)
            }
            opener = parent
            NotificationCenter.default.addObserver(self, selector: #selector(parentWillClose(_:)),
                                                   name: NSWindow.willCloseNotification, object: parent)
        }
        if let settingsWindow { attach(settingsWindow, to: parent) }
        return true
    }

    private func attach(_ child: NSWindow, to parent: NSWindow) {
        guard child !== parent, child.parent !== parent else { return }
        child.parent?.removeChildWindow(child)
        parent.addChildWindow(child, ordered: .above)
    }

    @objc private func parentWillClose(_ notification: Notification) {
        guard let parent = notification.object as? NSWindow, parent === opener else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: parent)
        mainWindows.remove(parent)
        opener = nil
        guard let child = settingsWindow, child.parent === parent else { return }
        parent.removeChildWindow(child)
        child.close()
        settingsWindow = nil
    }
}

@MainActor
struct NextupWindowReader: NSViewRepresentable {
    let resolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.resolve = resolve
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.resolve = resolve
    }

    final class Probe: NSView {
        var resolve: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { resolve?(window) }
        }
    }
}

@MainActor
private final class SettingsWindowAnchor {
    weak var window: NSWindow?
}

struct OpenSettingsButton<Label: View>: View {
    @Environment(\.openWindow) private var openWindow
    @State private var anchor = SettingsWindowAnchor()
    @ViewBuilder var label: Label

    var body: some View {
        Button {
            if SettingsWindowLink.shared.selectParent(anchor.window) { openWindow(id: SettingsWindow.id) }
        } label: { label }
        .background {
            NextupWindowReader { anchor.window = $0 }
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

struct OpenSettingsCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Settings…") {
            if SettingsWindowLink.shared.selectParent(nil) { openWindow(id: SettingsWindow.id) }
        }
        .keyboardShortcut(",", modifiers: .command)
    }
}
#endif
