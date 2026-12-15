import SwiftUI
import NextupKit

/// Edit Home: the rows on Home in their order, then the ones that could be added, by where they
/// come from. A sheet over Home on the Mac (changes show behind it), and a page in Settings.
struct HomeEditorView: View {
    @Environment(AppModel.self) private var model
    /// Settings has the appearance options on the page before this one.
    var showsAppearance = true
    @State private var dragging: String?
    @State private var confirmingReset = false

    var body: some View {
        let rows = model.arrangedHomeRows
        let on = rows.filter(model.isHomeRowOn)
        let off = rows.filter { !model.isHomeRowOn($0) }
        container {
            if showsAppearance { HomeAppearanceSection() }
            Section {
                if on.isEmpty { Text("No rows. Add some below.").foregroundStyle(.secondary) }
                onHome(on)
            } header: {
                Text("On Home")
            } footer: {
                Text("Drag rows into the order you want.")
            }
            if !off.isEmpty {
                Section("More Rows") {
                    ForEach(groups(off), id: \.name) { group in
                        DisclosureGroup {
                            ForEach(group.rows) { row in
                                HomeEditorRow(row: row, isOn: false) { set(row, on: true) }
                            }
                        } label: {
                            LabeledContent(group.name, value: group.rows.count, format: .number)
                        }
                    }
                }
            }
            Section {
                Button("Reset Home Rows…") { confirmingReset = true }
                    .disabled(model.preferences.homeRowOrder.isEmpty && model.preferences.homeRowVisibility.isEmpty)
                    .confirmationDialog("Reset Home rows?", isPresented: $confirmingReset) {
                        Button("Reset", role: .destructive) {
                            withAnimation {
                                model.preferences.homeRowOrder = []
                                model.preferences.homeRowVisibility = [:]
                            }
                        }
                    } message: {
                        Text("Home goes back to its original rows and order. Your lists and addons aren't affected.")
                    }
            }
        }
        .navigationTitle("Home Rows")
        .inlineTitle()
    }

    /// iPhone and iPad reorder in a List with handles; the Mac's grouped form has no reordering of
    /// its own, so its rows are dragged with the system's drag and drop.
    @ViewBuilder
    private func container<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        #if os(macOS)
        Form { content() }.formStyle(.grouped)
        #else
        List { content() }.environment(\.editMode, .constant(.active))
        #endif
    }

    private func onHome(_ rows: [HomeRowSpec]) -> some View {
        ForEach(rows) { row in
            HomeEditorRow(row: row, isOn: true) { set(row, on: false) }
                #if os(macOS)
                .onDrag {
                    dragging = row.id
                    return NSItemProvider(object: row.id as NSString)
                }
                .onDrop(of: [.text], delegate: RowDrop(target: row.id, dragging: $dragging) { move($0, to: row.id) })
                .contextMenu {
                    Button("Move to Top", systemImage: "arrow.up.to.line") { place(row.id, at: 0) }
                        .disabled(row.id == rows.first?.id)
                    Button("Move Up", systemImage: "arrow.up") { shift(row.id, by: -1) }
                        .disabled(row.id == rows.first?.id)
                    Button("Move Down", systemImage: "arrow.down") { shift(row.id, by: 1) }
                        .disabled(row.id == rows.last?.id)
                    Divider()
                    Button("Remove from Home", systemImage: "minus.circle") { set(row, on: false) }
                }
                #endif
        }
        #if os(iOS)
        .onMove { source, destination in
            var ids = rows.map(\.id)
            ids.move(fromOffsets: source, toOffset: destination)
            model.reorderHomeRows(ids)
        }
        #endif
    }

    private func set(_ row: HomeRowSpec, on: Bool) {
        withAnimation { model.setHomeRow(row, on: on) }
    }

    // MARK: Order

    private func place(_ id: String, at index: Int) {
        var ids = model.homeRows.map(\.id)
        guard let from = ids.firstIndex(of: id), ids.indices.contains(index), from != index else { return }
        ids.remove(at: from)
        ids.insert(id, at: index)
        withAnimation(.snappy(duration: 0.2)) { model.reorderHomeRows(ids) }
    }

    private func move(_ id: String, to target: String) {
        guard let index = model.homeRows.firstIndex(where: { $0.id == target }) else { return }
        place(id, at: index)
    }

    private func shift(_ id: String, by step: Int) {
        guard let index = model.homeRows.firstIndex(where: { $0.id == id }) else { return }
        place(id, at: index + step)
    }

    /// Rows by where they come from, sources in alphabetical order.
    private func groups(_ rows: [HomeRowSpec]) -> [(name: String, rows: [HomeRowSpec])] {
        Dictionary(grouping: rows, by: \.group).map { (name: $0.key, rows: $0.value) }.sorted { $0.name < $1.name }
    }
}

/// How cards and the top of Home look, shared by Edit Home and Settings.
struct HomeAppearanceSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section("Appearance") {
            Toggle("Featured Carousel", isOn: $model.preferences.showHero)
            #if os(macOS)
            HStack(alignment: .center) {
                Text("Artwork")
                Spacer(minLength: 12)
                MacGlassSegmentedPicker(selection: $model.preferences.landscapeCards, options: [false, true],
                                        title: "Artwork", segmentWidth: 88, compact: true) {
                    if $0 { Text("Landscape") }
                    else { Text("Posters") }
                }
            }
            #else
            Picker("Artwork", selection: $model.preferences.landscapeCards) {
                Text("Posters").tag(false)
                Text("Landscape").tag(true)
            }
            .pickerStyle(.segmented)
            #endif
            Toggle("Hide Titles and Ratings", isOn: $model.preferences.hideCardTitles)
        }
        Section {
            Toggle("One Continue Watching Row", isOn: $model.preferences.mergeContinueWatching)
            Picker("Continue Watching Artwork", selection: $model.preferences.continueWatchingArtwork) {
                ForEach(EpisodeArtworkChoice.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            Toggle("One Watchlist Row", isOn: $model.preferences.mergeWatchlists)
        } footer: {
            Text("Puts movies, shows and your connected accounts together instead of in a row each.")
        }
    }
}

/// One row: its symbol, name, where it comes from, and the button that adds or removes it.
private struct HomeEditorRow: View {
    let row: HomeRowSpec
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            #if os(macOS)
            if isOn { Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true) }
            #endif
            Image(systemName: row.symbol)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            Text(row.title).lineLimit(1)
            Spacer(minLength: 12)
            // Under its own source's heading the source needs no repeating.
            if let tag = row.tag, isOn || !row.group.hasPrefix(tag) {
                Text(tag).foregroundStyle(.secondary).lineLimit(1)
            }
            Button(action: toggle) {
                Image(systemName: isOn ? "minus.circle.fill" : "plus.circle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .contentShape(.circle)
            }
            // Plain: borderless would draw it in the accent colour.
            .buttonStyle(.plain)
            .help(isOn ? "Remove from Home" : "Add to Home")
            .accessibilityLabel(isOn ? "Remove \(row.title) from Home" : "Add \(row.title) to Home")
        }
        .contentShape(Rectangle())
    }
}

#if os(macOS)
/// Moves the dragged row as it passes over the others, so the list shows the result right away.
private struct RowDrop: DropDelegate {
    let target: String
    @Binding var dragging: String?
    let move: (String) -> Void

    func validateDrop(info: DropInfo) -> Bool { dragging != nil }
    func dropEntered(info: DropInfo) {
        if let dragging, dragging != target { move(dragging) }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
}

/// Edit Home over Home itself.
struct HomeEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Text("Edit Home").font(.headline).padding(.top, 18).padding(.bottom, 2)
            HomeEditorView()
        }
        .frame(width: 520)
        .frame(minHeight: 480, idealHeight: 660, maxHeight: 760)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .onExitCommand { dismiss() }
    }
}
#endif
