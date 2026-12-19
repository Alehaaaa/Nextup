import SwiftUI
import NextupKit
#if NEXTUP_MAC_TRIAL
import AppKit
#endif

/// Shown once, on first launch. Home and Search already work without any account, so every step
/// is optional: each opens the matching settings page, and "Start Watching" closes the sheet.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(SyncController.self) private var sync
    let onFinish: () -> Void
    #if NEXTUP_MAC_TRIAL
    private enum WelcomeTab: Hashable { case trial, setup }
    @State private var welcomeTab: WelcomeTab = .trial
    #endif

    var body: some View {
        let _ = model.accountsRevision
        NavigationStack {
            #if NEXTUP_MAC_TRIAL
            compactTrialWelcome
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
        #if NEXTUP_MAC_TRIAL
        .frame(width: 472, height: trialWelcomeHeight)
        #elseif os(macOS)
        .frame(minWidth: 620, idealWidth: 640, minHeight: 640, idealHeight: 680)
        #endif
    }

    #if NEXTUP_MAC_TRIAL
    private var trialWelcomeHeight: CGFloat {
        if welcomeTab == .setup { return 532 }
        switch model.trialStatus {
        case .notStarted, .needsInvite: return 438
        case .active, .expired, .locked: return 328
        }
    }

    /// The macOS window toolbar belongs to Home. A sheet uses the native segmented
    /// control in its content, avoiding a second tab bar and framed tab container.
    private var compactTrialWelcome: some View {
        GeometryReader { available in
            let showsFooter = welcomeTab == .setup || !trialIsActive
            ScrollView {
                VStack(spacing: 18) {
                    VStack(spacing: 8) {
                        Image(nsImage: NSApplication.shared.applicationIconImage)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 56, height: 56)
                            .accessibilityHidden(true)
                        Text("Welcome to Nextup").font(.title2.bold())
                    }

                    welcomeGlassTabs

                    switch welcomeTab {
                    case .trial:
                        trialPanel
                    case .setup:
                        setupOptions
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity)
                .frame(minHeight: welcomeTab == .setup ? 0 : max(0, available.size.height - (showsFooter ? 54 : 0)))
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsFooter { welcomeFooter }
            }
        }
    }

    private var welcomeFooter: some View {
        VStack(spacing: 0) {
            if welcomeTab == .setup { Divider().opacity(0.55) }
            Group {
                if welcomeTab == .setup {
                    startButton.keyboardShortcut(.defaultAction)
                } else {
                    Button("Skip for Now", role: .cancel) { onFinish() }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                }
            }
            .padding(.vertical, 11)
        }
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private var welcomeGlassTabs: some View {
        MacGlassSegmentedPicker(selection: $welcomeTab, options: [.trial, .setup], title: "Welcome options") { tab in
            if tab == .trial { Text("Trial") }
            else { Text("Setup") }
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
                    #if !NEXTUP_MAC_TRIAL
                    Text("Browse and search right away. Connect the services you use to play, track and sync. You can do all of this later in Settings.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                    #endif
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
            #if NEXTUP_MAC_TRIAL
            Text("Start Watching").padding(.horizontal, 18)
            #else
            Text("Start Watching").frame(maxWidth: 280)
            #endif
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
    }

    #if NEXTUP_MAC_TRIAL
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
            case .needsInvite(let end):
                Text("Resume your trial").font(.title2.bold())
                Text("Ends \(end.formatted(date: .abbreviated, time: .omitted))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let client = model.trialInvite {
                    InviteSetupView(client: client, inline: true)
                } else {
                    Text("Invite setup is unavailable.").foregroundStyle(.secondary)
                }
            case .active(let end):
                VStack(spacing: 7) {
                    Label("Trial active", systemImage: "checkmark.circle.fill")
                        .font(.title2.bold())
                    Text("Ends \(end.formatted(date: .abbreviated, time: .omitted))")
                        .foregroundStyle(.secondary)
                }
                startButton.keyboardShortcut(.defaultAction)
                    .padding(.top, 2)
            case .locked:
                TrialKeychainUnlockView()
            case .expired:
                Text("Trial ended").font(.title2.bold())
                Button("Open Setup") { welcomeTab = .setup }
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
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

#if os(macOS)
/// The app asks for permission, not new service credentials. macOS only gets
/// involved after a click. Keeping this screen open makes the pCloud step visible.
struct MacSavedConnectionsWelcome: View {
    @Environment(SyncController.self) private var sync
    @State private var attempted = false
    var onFinish: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 17) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().interpolation(.high)
                .frame(width: 56, height: 56).accessibilityHidden(true)
            Text("Unlock saved credentials").font(.title2.bold())
            VStack(spacing: 8) {
                Text("After an update, macOS may ask you to unlock your saved credentials in Keychain.")
                Text("If macOS offers Always Allow, it keeps this copy of Nextup connected after you quit.")
                    .font(.callout)
            }
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center).frame(maxWidth: 350)
            if sync.isReconnectingSavedConnections {
                ProgressView().controlSize(.small)
                Text(sync.savedConnectionStatus?.locked == true ? "Waiting for Keychain…" : "Reconnecting and restoring saved keys…")
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.updatesFrequently)
            } else if attempted {
                Text(sync.lastError ?? (sync.isConnected
                    ? (sync.lastRestoredConnectionCount > 0 ? "\(sync.account.preset.displayName) connected. Saved keys restored." : "\(sync.account.preset.displayName) is connected. No further unlock is needed.")
                    : "Nextup still can’t read the saved sync password. Your existing connections haven’t been erased."))
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 350)
            }
            if !attempted || sync.savedConnectionStatus?.locked == true || sync.savedWebDAVPasswordUnavailable {
                Button(attempted ? "Try Again" : "Unlock Keychain") {
                    Task {
                        attempted = true
                        await sync.unlockSavedConnections()
                        if sync.isConnected && sync.lastError == nil { onFinish?() }
                    }
                }
                .buttonStyle(.glassProminent).controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(sync.isReconnectingSavedConnections)
            }
            if let onFinish {
                Button(attempted ? "Continue" : "Not Now", action: onFinish)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .disabled(sync.isReconnectingSavedConnections)
            }
        }
        .padding(28)
        .frame(minWidth: 410, minHeight: 310)
        .interactiveDismissDisabled(sync.isReconnectingSavedConnections)
    }
}
#endif
