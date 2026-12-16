import SwiftUI
import NextupKit

struct HomeSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            HomeAppearanceSection()
            Section {
                NavigationLink("Home Rows") { HomeEditorView(showsAppearance: false) }
                NavigationLink("Collections") { CollectionsSettingsView() }
            } footer: {
                Text("Choose which rows Home shows and drag them into order. Edit Home at the bottom of Home does the same.")
            }
            Section {
                NavigationLink("Followed People") { FollowedDirectorsSettingsView() }
            } footer: {
                Text("Follow actors and directors on their profiles to discover unwatched films on Home.")
            }
            Section {
                NavigationLink { QuickAccessSettingsView() } label: {
                    LabeledContent("Quick Access", value: quickAccessSummary)
                }
            } footer: {
                Text("Shortcuts next to Settings at the top right of Home, such as Clips. Pin as many as you like.")
            }
            Section {
                Toggle("Hide Spoilers", isOn: $model.preferences.hideSpoilers)
            } header: {
                Text("Title Details")
            } footer: {
                Text("Blurs the stills, titles and descriptions of episodes you haven't watched yet, on title pages and in Downloads.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Home")
    }

    private var quickAccessSummary: String {
        let pinned = model.preferences.quickAccess
        switch pinned.count {
        case 0: return "None"
        case 1: return pinned[0].title
        default: return "\(pinned.count) pinned"
        }
    }
}

private struct FollowedDirectorsSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            if model.followedDirectors.isEmpty {
                ContentUnavailableView("No Followed People", systemImage: "film",
                                       description: Text("Open an actor or director’s profile to follow them."))
            }
            ForEach(model.followedDirectors) { director in
                LabeledContent {
                    Button("Unfollow") { model.toggleDirectorFollow(director) }
                        .accessibilityLabel("Unfollow \(director.name)")
                } label: {
                    Text(director.name)
                }
            }
        }
        .navigationTitle("Followed People")
    }
}
