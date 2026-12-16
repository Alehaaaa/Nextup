import SwiftUI
import NextupKit

/// Native Settings: app behavior first, then connections, content and storage.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(SyncController.self) private var sync

    var body: some View {
        let _ = model.accountsRevision
        Form {
            Section {
                NavigationLink {
                    HomeSettingsView()
                } label: {
                    Label("Home", systemImage: "house")
                }
                NavigationLink {
                    PlaybackSettingsView()
                } label: {
                    Label("Playback", systemImage: "play.rectangle")
                }
                NavigationLink {
                    SourceSettingsView()
                } label: {
                    settingsLabel("Sources & Filters", symbol: "line.3.horizontal.decrease", value: sourcesSummary)
                }
                NavigationLink {
                    DownloadSettingsView()
                } label: {
                    settingsLabel("Downloads", symbol: "arrow.down.circle", value: model.preferences.seriesDownload.title)
                }
                NavigationLink {
                    RatingsSettingsView()
                } label: {
                    settingsLabel("Ratings", symbol: "star", value: ratingsSummary)
                }
            } header: {
                Text("App")
            }

            Section {
                NavigationLink {
                    ConnectionsSettingsView()
                } label: {
                    settingsLabel("Connections", symbol: "link", value: connectionsSummary)
                }
            } footer: {
                Text("Debrid, trackers, metadata and sync.")
            }

            Section {
                NavigationLink {
                    Form { AddonsSection() }.formStyle(.grouped).navigationTitle("Addons")
                } label: {
                    settingsLabel("Addons", symbol: "puzzlepiece.extension", value: "\(model.addons.filter(\.enabled).count) on")
                }
                NavigationLink {
                    ProvidersSettingsView()
                } label: {
                    let _ = model.providersRevision
                    settingsLabel("Providers", symbol: "magnifyingglass", value: "\(model.providers.enabledEngines.count) on")
                }
            } header: {
                Text("Content")
            }

            CacheSection()
            AboutSection()
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }

    private func settingsLabel(_ title: LocalizedStringKey, symbol: String, value: String) -> some View {
        LabeledContent {
            Text(value)
        } label: {
            Label(title, systemImage: symbol)
        }
    }

    private var connectionsSummary: String {
        let connected = [
            !model.configuredDebrid.isEmpty,
            model.trakt.isSignedIn,
            model.simkl.isSignedIn,
            model.mdblist.isConfigured,
            model.hasTMDB,
            model.omdb.isConfigured,
            sync.isConnected,
        ].filter { $0 }.count
        return connected == 0 ? "None" : "\(connected) connected"
    }

    private var ratingsSummary: String {
        guard model.hasRatingProvider else { return "TMDB only" }
        let shown = model.preferences.ratingOrderFull.filter { !model.preferences.hiddenRatings.contains($0) }
        return "\(shown.count) shown"
    }

    private var sourcesSummary: String {
        let count = model.preferences.activeSourceFilterCount
        return count == 0 ? model.preferences.sourceSort.title : (count == 1 ? "1 filter" : "\(count) filters")
    }
}

// MARK: Cache

struct CacheSection: View {
    @Environment(AppModel.self) private var model
    @State private var size: Int64?
    @State private var clearing = false

    var body: some View {
        Section {
            LabeledContent("Saved Answers and Artwork", value: size.map { Format.bytes($0) ?? "None" } ?? "…")
            Button(clearing ? "Clearing…" : "Clear Cache", role: .destructive) {
                clearing = true
                Task {
                    await model.clearCaches()
                    size = await model.cacheSize()
                    clearing = false
                }
            }
            .disabled(clearing)
        } header: {
            Text("Storage")
        } footer: {
            Text("Titles, lists and ratings are kept for hours to days so pages open instantly and work offline. Downloads are not affected.")
        }
        .task { size = await model.cacheSize() }
    }
}

// MARK: About

struct AboutSection: View {
    var body: some View {
        Section {
            LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
            #if os(iOS)
            UpdateRows()
            #endif
            Link("Source Code", destination: URL(string: "https://github.com/Alehaaaa/nextup")!)
            if let log = Log.currentFile {
                ShareLink("Share Log", item: log)
            }
        } header: {
            Text("About")
        } footer: {
            Text("An unofficial fork of Debrify, not affiliated with the Debrify project.")
        }
    }
}

#if os(iOS)
/// Check for Updates, and an Update button when the source has a newer build.
private struct UpdateRows: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        let updates = model.updates
        if let release = updates.available {
            Button {
                openURL.firstAccepted(updates.installURLs(for: release))
            } label: {
                LabeledContent("Update to \(release.version)") {
                    Image(systemName: "arrow.down.circle.fill")
                }
            }
            if !release.notes.isEmpty {
                Text(release.notes).font(.footnote).foregroundStyle(.secondary)
            }
        }
        Button {
            Task { await updates.check() }
        } label: {
            LabeledContent("Check for Updates") {
                if updates.checking {
                    ProgressView()
                } else {
                    Text(status(updates)).font(.footnote)
                }
            }
        }
        .disabled(updates.checking)
    }

    private func status(_ updates: UpdateChecker) -> String {
        if let error = updates.lastError { return error }
        if updates.available != nil { return "Update available" }
        guard let checked = updates.lastChecked else { return "" }
        return "Up to date · " + checked.formatted(.relative(presentation: .named))
    }
}
#endif
