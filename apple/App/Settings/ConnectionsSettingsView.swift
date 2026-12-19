import SwiftUI
import NextupKit

/// Every service Nextup signs in to, split by what it does. Each row opens that service's page.
struct ConnectionsSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(SyncController.self) private var sync
    var scope: SettingsConnectionScope = .all
    #if os(macOS)
    @State private var checkingKeychain = false
    #endif

    var body: some View {
        @Bindable var model = model
        let _ = model.accountsRevision
        Form {
            if scope == .all {
            #if NEXTUP_MAC_TRIAL
                Section {
                    TrialAccessSection()
                } header: {
                    Text("Trial Access")
                }
            #endif
            }
            #if os(macOS)
            if scope == .all, let vault = model.secrets as? MacConnectionKeychain,
               vault.status.confirmedVaultUnavailable || vault.status.webDAVUnavailable || vault.status.confirmedUnsyncedConnections {
                Section("Keychain Access") {
                    Button(sync.isConnected && !vault.status.locked ? "Restore from Sync" : "Unlock & Reconnect") {
                        checkingKeychain = true
                        Task {
                            if sync.isConnected && !vault.status.locked { await sync.syncNow(restoreConnections: true) }
                            else { await sync.unlockSavedConnections() }
                            checkingKeychain = false
                        }
                    }
                    .disabled(checkingKeychain)
                    if vault.status.locked {
                        Text("Unlock your saved connections here when you’re ready.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Some saved connections couldn’t be restored. Nextup hasn’t changed the originals.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            #endif
            if scope != .tracking {
                Section {
                    ForEach(DebridService.allCases) { service in
                        ServiceLink(title: service.displayName, connected: !model.secret(service.secretKey).isEmpty,
                                    statusOverride: missingStatus(service.secretKey, connected: !model.secret(service.secretKey).isEmpty)) {
                            DebridAccountRow(service: service)
                        }
                    }
                    if model.configuredDebrid.count > 1 {
                        Picker("Play Torrents With", selection: $model.preferredDebrid) {
                            Text("Automatic").tag(DebridService?.none)
                            ForEach(model.configuredDebrid) { Text($0.displayName).tag(DebridService?.some($0)) }
                        }
                    }
                } header: {
                    Text("Debrid")
                } footer: {
                    Text("Turns torrent sources into streams you can play and download.")
                }

            }
            if scope != .debrid {
                Section {
                    ServiceLink(title: "Trakt", connected: model.trakt.isSignedIn,
                                statusOverride: traktStatus) { TraktSection() }
                    ServiceLink(title: "Simkl", connected: model.simkl.isSignedIn,
                                statusOverride: missingStatus(SecretKey.simklToken, connected: model.simkl.isSignedIn)) { SimklSection() }
                    ServiceLink(title: "MDBList", connected: model.mdblist.isConfigured,
                                statusOverride: missingStatus(SecretKey.mdblistKey, connected: model.mdblist.isConfigured)) { MDBListSection() }
                } header: {
                    Text("Trackers")
                } footer: {
                    Text("Keep your history and watchlists in sync, and add their lists to Home.")
                }

            }
            if scope == .all {
                Section {
                    ServiceLink(title: "TMDB", connected: model.hasTMDB,
                                statusOverride: missingStatus(SecretKey.tmdbToken, connected: model.hasTMDB)) { MetadataSection() }
                    ServiceLink(title: "OMDb", connected: model.omdb.isConfigured,
                                statusOverride: missingStatus(SecretKey.omdbKey, connected: model.omdb.isConfigured)) { OMDbSection() }
                    NavigationLink("Amazon X-Ray") { AmazonXRaySettingsView() }
                } header: {
                    Text("Metadata")
                } footer: {
                    Text("Artwork, details and scores on title pages.")
                }

                Section {
                    NavigationLink {
                        SyncSettingsView()
                    } label: {
                        LabeledContent("Sync") {
                            if sync.isConnected {
                                Text(sync.account.preset.displayName)
                            } else {
                                Text(sync.account.username.isEmpty ? "Off" :
                                    (missingStatus(SecretKey.webDAVPassword, connected: false) ?? "Off"))
                            }
                        }
                    }
                } footer: {
                    Text("Keeps addons, accounts and what you watch the same on all your Apple devices.")
                }
            }
        }
        .nextupSettingsForm()
        .navigationTitle(scope.title)
    }

    private func missingStatus(_ key: String, connected: Bool) -> LocalizedStringKey? {
        #if os(macOS)
        if !connected {
            if sync.isReconnectingSavedConnections || sync.isRestoringSavedConnections { return "Restoring…" }
            if (model.secrets as? MacConnectionKeychain)?.needsAccess(for: key) == true {
                return "Unlock to check"
            }
        }
        #endif
        return nil
    }

    private var traktStatus: LocalizedStringKey? {
        if model.trakt.requiresReauthorization { return "Reconnect required" }
        guard model.trakt.isSignedIn else { return missingStatus(SecretKey.traktSession, connected: false) }
        switch model.traktHistoryStatus {
        case .notChecked, .syncing: return "Connected"
        case .failed: return "History sync failed"
        case .reconnect: return "Reconnect required"
        case .synced: return "Connected"
        }
    }
}

enum SettingsConnectionScope {
    case all, debrid, tracking

    var title: LocalizedStringKey {
        switch self {
        case .all: "Connections"
        case .debrid: "Playback accounts"
        case .tracking: "Trackers"
        }
    }
}

extension View {
    /// Keep a comfortable reading width on Mac; retain native grouped rows on iPhone.
    func nextupSettingsForm() -> some View {
        formStyle(.grouped)
            #if os(macOS)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            #endif
    }
}

/// A row that opens one service's page, saying whether it is connected.
private struct ServiceLink<Page: View>: View {
    let title: String
    let connected: Bool
    var statusOverride: LocalizedStringKey? = nil
    @ViewBuilder let page: () -> Page

    var body: some View {
        NavigationLink {
            Form { page() }.nextupSettingsForm().navigationTitle(title)
        } label: {
            LabeledContent(title) {
                Text(statusOverride ?? (connected ? "Connected" : "Not set"))
            }
        }
    }
}

/// Keep secure entry native, and align its label and value like the other Mac settings rows.
private struct SettingsCredentialField: View {
    let title: LocalizedStringKey
    let prompt: LocalizedStringKey
    @Binding var text: String

    init(_ title: LocalizedStringKey, prompt: LocalizedStringKey, text: Binding<String>) {
        self.title = title
        self.prompt = prompt
        _text = text
    }

    var body: some View {
        #if os(macOS)
        LabeledContent(title) {
            SecureField(title, text: $text, prompt: Text(prompt))
                .labelsHidden()
                .textFieldStyle(.plain)
                .textContentType(.password)
                .multilineTextAlignment(.trailing)
                .frame(minWidth: 125)
        }
        .frame(minHeight: 30)
        #else
        SecureField(title, text: $text)
        #endif
    }
}

// MARK: Debrid

struct DebridAccountRow: View {
    @Environment(AppModel.self) private var model
    let service: DebridService
    @State private var key = ""
    @State private var status: String?
    @State private var checking = false

    var body: some View {
        Section {
            SettingsCredentialField("API Key", prompt: "Paste API key", text: $key)
                .textContentType(.password)
                .autocorrectionDisabled()
                .onSubmit { Task { await verify() } }
            if !model.secret(service.secretKey).isEmpty {
                LabeledContent("Account") {
                    if checking {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(status ?? "Connected").foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        } footer: {
            Link("Get an API key from \(service.displayName)", destination: service.apiKeyPageURL)
                .font(.footnote)
        }
        Section {
            Button(checking ? "Checking…" : "Save & Verify") { Task { await verify() } }
                .disabled(key.isEmpty || checking || key == model.secret(service.secretKey) && status != nil)
            if !model.secret(service.secretKey).isEmpty {
                Button("Remove Key", role: .destructive) {
                    key = ""
                    status = nil
                    model.setSecret(nil, for: service.secretKey)
                }
            }
        }
        .onAppear { key = model.secret(service.secretKey) }
        // Sync can bring an account in while this page is open.
        .onChange(of: model.accountsRevision) { key = model.secret(service.secretKey) }
        // A saved key (typed here or brought in by sync) shows its account straight away.
        .task(id: model.secret(service.secretKey)) {
            status = nil
            if !model.secret(service.secretKey).isEmpty { await checkAccount() }
        }
    }

    private func verify() async {
        model.setSecret(key, for: service.secretKey)
        await checkAccount()
    }

    /// The account behind the saved key: name, and premium until when.
    private func checkAccount() async {
        checking = true
        defer { checking = false }
        guard let provider = DebridFactory.provider(service, secrets: model.secrets) else { return }
        do {
            let account = try await provider.account()
            var text = account.username + (account.isPremium ? " · Premium" : " · Not premium")
            if let until = account.premiumUntil { text += " until \(until.formatted(date: .abbreviated, time: .omitted))" }
            status = text
        } catch {
            status = error.localizedDescription
        }
    }
}

// MARK: Metadata

struct MetadataSection: View {
    @Environment(AppModel.self) private var model
    @State private var token = ""

    var body: some View {
        Section {
            SettingsCredentialField("TMDB read access token", prompt: "Paste read token", text: $token)
                .textContentType(.password)
                .autocorrectionDisabled()
            HStack {
                Button("Save") { model.setSecret(token, for: SecretKey.tmdbToken) }
                    .disabled(token == model.secret(SecretKey.tmdbToken))
                Spacer()
                Link("Get a token", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
            }
        } footer: {
            Text(model.hasTMDB ? "Connected. Home, search and title pages use TMDB."
                               : "Powers Home, search and title pages. Without it, Nextup uses your catalog addons.")
        }
        .onAppear { token = model.secret(SecretKey.tmdbToken) }
        // Sync can bring an account in while this page is open.
        .onChange(of: model.accountsRevision) { token = model.secret(SecretKey.tmdbToken) }
    }
}

// MARK: API keys

struct OMDbSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        APIKeySection(
            secretKey: SecretKey.omdbKey, isConfigured: model.omdb.isConfigured,
            linkTitle: "Get a free key", link: URL(string: "https://www.omdbapi.com/apikey.aspx")!,
            footer: "Adds IMDb, Rotten Tomatoes and Metacritic scores. The free key allows 1,000 titles a day; scores are saved, so each title is asked for once."
        ) { status in
            guard model.omdb.isConfigured else { status.wrappedValue = nil; return }
            status.wrappedValue = "Checking…"
            do {
                let found = try await model.omdb.ratings(imdbID: "tt0111161", cacheFor: 0)
                status.wrappedValue = found.isEmpty ? "OMDb answered, but without scores." : "Connected."
            } catch {
                status.wrappedValue = "OMDb didn't accept this key: \(error.localizedDescription)"
            }
        }
    }
}

struct MDBListSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        APIKeySection(
            secretKey: SecretKey.mdblistKey, isConfigured: model.mdblist.isConfigured,
            linkTitle: "Get an API key", link: URL(string: "https://mdblist.com/preferences/")!,
            footer: "Scrobbles what you watch, adds your watchlist and lists to Home and Discover, and supplies ratings."
        ) { status in
            status.wrappedValue = "Checking…"
            do {
                let account = try await model.mdblist.account()
                status.wrappedValue = "Connected" + (account.username.map { " as \($0)" } ?? "") + "."
                await model.refreshMDBListLists()
            } catch {
                status.wrappedValue = "MDBList didn't accept this key: \(error.localizedDescription)"
            }
        }
    }
}

/// A service that needs only an API key: the field, Save (which checks the key), where to get
/// one, and Remove. The footer shows the check's result in place of the description.
private struct APIKeySection: View {
    @Environment(AppModel.self) private var model
    let secretKey: String
    let isConfigured: Bool
    let linkTitle: LocalizedStringKey
    let link: URL
    let footer: String
    /// Runs after the key is saved, writing its progress and result into the status line.
    let verify: @MainActor (_ status: Binding<String?>) async -> Void
    @State private var key = ""
    @State private var status: String?

    var body: some View {
        Section {
            SettingsCredentialField("API Key", prompt: "Paste API key", text: $key)
                .autocorrectionDisabled()
                .onSubmit(save)
            Button("Save") { save() }.disabled(key.trimmingCharacters(in: .whitespaces) == model.secret(secretKey))
            Link(linkTitle, destination: link)
            if isConfigured {
                Button("Remove Key", role: .destructive) {
                    model.setSecret(nil, for: secretKey)
                    key = ""
                    status = nil
                }
            }
        } footer: {
            Text(status ?? footer)
        }
        .onAppear { key = model.secret(secretKey) }
        // Sync can bring an account in while this page is open.
        .onChange(of: model.accountsRevision) { key = model.secret(secretKey) }
    }

    private func save() {
        model.setSecret(key, for: secretKey)
        Task { await verify($status) }
    }
}
