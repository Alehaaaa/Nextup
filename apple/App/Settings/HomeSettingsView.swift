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
    @Environment(\.dynamicTypeSize) private var typeSize

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 158 : 110, maximum: 180),
                  spacing: 16, alignment: .top)]
    }

    var body: some View {
        Group {
            if model.followedDirectors.isEmpty {
                ContentUnavailableView("No Followed People", systemImage: "person.2",
                                       description: Text("Open an actor or director’s profile to follow them."))
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                        ForEach(model.followedDirectors) { person in tile(person) }
                    }
                    .padding(.horizontal, Theme.gutter)
                    .padding(.vertical, 16)
                }
            }
        }
        .navigationTitle("Followed People")
        .navigationDestination(for: BrowseSource.self) { BrowseView(source: $0) }
        .navigationDestination(for: MediaItem.self) { TitleDetailView(item: $0) }
    }

    private func tile(_ person: TMDBRef) -> some View {
        NavigationLink(value: BrowseSource.person(person)) {
            VStack(spacing: 7) {
                RoundedRectangle(cornerRadius: Theme.corner)
                    .fill(.quaternary)
                    .aspectRatio(0.8, contentMode: .fit)
                    .overlay {
                        HeroImage(url: person.imageURL, showsCachedPreview: true) { _ in
                            Color.clear.overlay {
                                Image(systemName: "person.fill")
                                    .font(.largeTitle)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.corner))
                    .accessibilityHidden(true)
                Text(person.name)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Unfollow", systemImage: "person.crop.circle.badge.minus", role: .destructive) {
                unfollow(person)
            }
        }
        .accessibilityAction(named: Text("Unfollow")) { unfollow(person) }
    }

    private func unfollow(_ person: TMDBRef) {
        if model.isFollowingDirector(person.id) { model.toggleDirectorFollow(person) }
    }
}
