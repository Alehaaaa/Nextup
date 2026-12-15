import SwiftUI
import NextupKit

/// Shown once, on first launch. Home and Search already work without any account, so every step
/// is optional: each opens the matching settings page, and "Start Watching" closes the sheet.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(SyncController.self) private var sync
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let _ = model.accountsRevision
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    VStack(spacing: 10) {
                        Image(systemName: "play.tv.fill")
                            .font(.system(size: 52))
                            .foregroundStyle(Theme.accent)
                        Text("Welcome to Nextup")
                            .font(.largeTitle.bold())
                        Text("Browse and search right away. Connect the services you use to play, track and sync. You can do all of this later in Settings.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 460)
                    }
                    .padding(.top, 24)

                    #if NEXTUP_MAC_TRIAL
                    TrialAccessSection()
                        .frame(maxWidth: 520)
                    #endif

                    VStack(spacing: 12) {
                        step(symbol: "arrow.triangle.2.circlepath", title: "Sync from another device",
                             detail: "Sign in to your WebDAV account to bring over settings, accounts and progress.",
                             done: sync.isConnected) {
                            SyncSettingsView()
                        }
                        step(symbol: "bolt.fill", title: "Connect a debrid service",
                             detail: "Turns torrent sources into streams you can play and download.",
                             done: !model.configuredDebrid.isEmpty) {
                            ConnectionsSettingsView()
                        }
                        step(symbol: "puzzlepiece.extension.fill", title: "Install addons",
                             detail: "Add catalogs to Home and more sources for every title.",
                             done: !model.addons.isEmpty) {
                            Form { AddonsSection() }.formStyle(.grouped).navigationTitle("Addons")
                        }
                        step(symbol: "checkmark.circle.fill", title: "Track what you watch",
                             detail: "Trakt, Simkl or MDBList keep your history and watchlists in step.",
                             done: model.trakt.isSignedIn || model.simkl.isSignedIn || model.mdblist.isConfigured) {
                            ConnectionsSettingsView()
                        }
                    }
                    .frame(maxWidth: 520)

                    Button {
                        dismiss()
                    } label: {
                        Text("Start Watching").frame(maxWidth: 280)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Theme.gutter)
                .padding(.bottom, 28)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Skip") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 640, minHeight: 640, idealHeight: 680)
        #endif
    }

    private func step<Destination: View>(symbol: String, title: String, detail: String, done: Bool,
                                         @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink {
            destination()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: done ? "checkmark.circle.fill" : "chevron.right")
                    .foregroundStyle(done ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Theme.corner))
        }
        .buttonStyle(.plain)
    }
}
