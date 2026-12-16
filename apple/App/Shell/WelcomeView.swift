import SwiftUI
import NextupKit
#if os(macOS)
import AppKit
#endif

/// Shown once, on first launch. Home and Search already work without any account, so every step
/// is optional: each opens the matching settings page, and "Start Watching" closes the sheet.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(SyncController.self) private var sync
    let onFinish: () -> Void

    var body: some View {
        let _ = model.accountsRevision
        NavigationStack {
            #if os(macOS)
            macWelcome
            #else
            welcomePage {
                setupOptions
                startButton.keyboardShortcut(.defaultAction)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Skip") { onFinish() }
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 472, minHeight: 420, idealHeight: 520)
        #endif
    }

    #if os(macOS)
    private var macWelcome: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                Text("Welcome to Nextup").font(.title2.bold())
                Text("Browse now, or connect the services you use.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                setupOptions
            }
            .padding(22)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                startButton.keyboardShortcut(.defaultAction)
                    .padding(.vertical, 11)
            }
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Skip") { onFinish() }
            }
        }
    }
    #endif

    private func welcomePage<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 10) {
                    Image(systemName: "play.tv.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                    Text("Welcome to Nextup").font(.largeTitle.bold())
                    Text("Browse and search right away. Connect the services you use to play, track and sync. You can do all of this later in Settings.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }
                .padding(.top, 24)
                content()
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 28)
        }
    }

    private var startButton: some View {
        Button {
            onFinish()
        } label: {
            Text("Start Watching").frame(maxWidth: 280)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
    }

    private var setupOptions: some View {
        VStack(spacing: 12) {
            step(symbol: "arrow.triangle.2.circlepath", title: "Sync from another device",
                 detail: "Sign in to your WebDAV account to bring over settings, accounts and progress.",
                 done: sync.isConnected) {
                SyncSettingsView()
            }
            step(symbol: "bolt.fill", title: "Connect a debrid service",
                 detail: "Turns torrent sources into streams you can play and download.",
                 done: !model.configuredDebrid.isEmpty) {
                ConnectionsSettingsView(scope: .debrid)
            }
            step(symbol: "puzzlepiece.extension.fill", title: "Install addons",
                 detail: "Add catalogs to Home and more sources for every title.",
                 done: !model.addons.isEmpty) {
                Form { AddonsSection() }.nextupSettingsForm().navigationTitle("Addons")
            }
            step(symbol: "checkmark.circle.fill", title: "Track what you watch",
                 detail: "Trakt, Simkl or MDBList keep your history and watchlists in step.",
                 done: model.trakt.isSignedIn || model.simkl.isSignedIn || model.mdblist.isConfigured) {
                ConnectionsSettingsView(scope: .tracking)
            }
        }
        .frame(maxWidth: 520)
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
