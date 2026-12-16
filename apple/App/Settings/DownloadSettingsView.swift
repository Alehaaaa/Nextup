import SwiftUI
import NextupKit

struct DownloadSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        @Bindable var downloads = model.downloads
        Form {
            Section {
                Picker("When You Press Download", selection: $model.preferences.downloadMode) {
                    ForEach(DownloadMode.allCases) { Text($0.title).tag($0) }
                }
                Picker("For Shows", selection: $model.preferences.seriesDownload) {
                    ForEach(SeriesDownload.allCases) { Text($0.title).tag($0) }
                }
                if model.preferences.seriesDownload == .next {
                    Stepper("Next \(model.preferences.nextEpisodeCount) Episodes",
                            value: $model.preferences.nextEpisodeCount, in: 2...20)
                }
            } footer: {
                Text("When you download several episodes at once, Nextup automatically picks the best source for each.")
            }

            Section {
                Picker("Highest Quality", selection: $model.preferences.downloadMaxQuality) {
                    Text("No Limit").tag(0)
                    ForEach([StreamQuality.uhd2160, .hd1080, .hd720, .sd], id: \.self) { Text($0.label).tag($0.rawValue) }
                }
                #if os(iOS)
                Toggle("Download Over Cellular", isOn: $model.preferences.downloadOverCellular)
                #endif
            } footer: {
                Text("Applies when Nextup picks the source. Sources you choose yourself download as they are.")
            }

            Section {
                Picker("Storage Budget", selection: $downloads.automaticBudgetGB) {
                    Text("No Limit").tag(0)
                    ForEach([2, 5, 10, 20, 50, 100], id: \.self) { size in
                        Text("\(size) GB").tag(size)
                    }
                }
                Toggle("Remove Watched Auto-Downloads", isOn: $downloads.removesWatchedAutomatic)
            } header: {
                Text("Automatic Downloads")
            } footer: {
                Text("The budget applies on this device and only limits automatic downloads. After 24 hours, Nextup can remove watched episodes it downloaded automatically. It never removes files you downloaded or added yourself.")
            }
            .onChange(of: downloads.automaticBudgetGB) { _, _ in Task { await model.topUpAllAutoDownloads() } }
            .onChange(of: downloads.removesWatchedAutomatic) { _, enabled in
                if enabled { model.cleanWatchedDownloads() }
            }

            Section {
                LabeledContent("Used by Downloads", value: Format.bytes(model.downloads.usedBytes) ?? "None")
                if let free = DownloadManager.availableBytes, let text = Format.bytes(free) {
                    LabeledContent("Available", value: text)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Downloads")
    }
}
