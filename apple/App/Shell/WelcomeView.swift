import SwiftUI
import NextupKit

/// Shown once, on first launch. Home and Search already work without any account, so every step
/// is optional: each opens the matching settings page, and "Start Watching" closes the sheet.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(SyncController.self) private var sync
    @Environment(\.dismiss) private var dismiss
    #if NEXTUP_MAC_TRIAL
    private enum WelcomeTab: Hashable { case trial, setup }
    @State private var welcomeTab: WelcomeTab = .trial
    #endif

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
                        #if !NEXTUP_MAC_TRIAL
                        Text("Browse and search right away. Connect the services you use to play, track and sync. You can do all of this later in Settings.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 460)
                        #endif
                    }
                    .padding(.top, 24)

                    #if NEXTUP_MAC_TRIAL
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            welcomeTabButton(.trial, title: "Trial", icon: "ticket")
                            welcomeTabButton(.setup, title: "Setup", icon: "slider.horizontal.3")
                        }
                        .controlSize(.large)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Welcome options")
                    }

                    switch welcomeTab {
                    case .trial: trialPanel
                    case .setup: setupOptions
                    }
                    #else
                    setupOptions
                    #endif

                    #if NEXTUP_MAC_TRIAL
                    if welcomeTab == .setup || trialIsActive {
                        startButton
                    }
                    #else
                    startButton.keyboardShortcut(.defaultAction)
                    #endif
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

    private var startButton: some View {
        Button {
            dismiss()
        } label: {
            Text("Start Watching").frame(maxWidth: 280)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
    }

    #if NEXTUP_MAC_TRIAL
    @ViewBuilder
    private func welcomeTabButton(_ tab: WelcomeTab, title: LocalizedStringKey, icon: String) -> some View {
        let button = Button {
            welcomeTab = tab
        } label: {
            Label(title, systemImage: icon)
                .font(.headline)
                .frame(minWidth: 112)
        }
        .accessibilityAddTraits(welcomeTab == tab ? .isSelected : [])

        if welcomeTab == tab {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.glass)
        }
    }

    private var trialIsActive: Bool {
        if case .active = model.trialStatus { return true }
        return false
    }

    private var trialPanel: some View {
        VStack(spacing: 14) {
            switch model.trialStatus {
            case .notStarted:
                Text("30-day trial").font(.title2.bold())
                if let client = model.trialInvite {
                    InviteSetupView(client: client, inline: true)
                        .padding(.top, 4)
                } else {
                    Text("Invite setup is unavailable.").foregroundStyle(.secondary)
                }
                Text("After 30 days, connect your own provider.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .active(let end):
                Label("Trial active", systemImage: "checkmark.circle.fill")
                    .font(.title2.bold())
                Text("Ends \(end.formatted(date: .abbreviated, time: .omitted))")
                    .foregroundStyle(.secondary)
            case .expired:
                Text("Trial ended").font(.title2.bold())
                Button("Open Setup") { welcomeTab = .setup }
            }
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 16)
        .frame(maxWidth: 460)
        .task { model.refreshTrial() }
    }
    #endif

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
