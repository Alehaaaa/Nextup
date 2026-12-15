#if NEXTUP_MAC_TRIAL
import Foundation
import SwiftUI
import NextupKit

enum TrialNetwork {
    // OMDb carries its key in the HTTPS query. Do not let URLCache persist the request.
    static let http = HTTPClient(session: URLSession(configuration: .ephemeral))
}

/// No cloud-library API or account details are exposed by a pilot credential.
struct TrialDebrid: DebridProvider {
    let service = DebridService.allDebrid
    let access: TrialAccess

    func account() async throws -> DebridAccount {
        throw DebridError.provider("Account details are unavailable for trial access.")
    }

    func resolve(magnet: String, hint: FileHint) async throws -> ResolvedStream {
        let access = self.access
        let client = AllDebridClient(keyProvider: { access.allDebridKey() }, http: TrialNetwork.http)
        let result = try await client.resolve(magnet: magnet, hint: hint)
        guard access.allDebridKey() != nil else {
            throw DebridError.provider("The trial ended. Connect your own debrid account in Settings.")
        }
        return result
    }
}

struct TrialAccessSection: View {
    @Environment(AppModel.self) private var model
    @State private var showingSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.trialStatus {
            case .notStarted:
                Text("30-day private trial").font(.headline)
                Text("Includes AllDebrid, TMDB metadata and OMDb ratings.")
                if model.trialInvite != nil {
                    Button("Redeem Invite…") { showingSetup = true }
                } else {
                    Text("Invite activation isn’t configured in this build.").foregroundStyle(.secondary)
                }
            case .needsInvite(let end):
                Text("Resume your trial").font(.headline)
                Text("Ends \(end.formatted(date: .abbreviated, time: .omitted))")
                    .foregroundStyle(.secondary)
                if model.trialInvite != nil {
                    Button("Enter Invite…") { showingSetup = true }
                }
            case .active(let end):
                Text("Trial ends \(end.formatted(date: .abbreviated, time: .shortened))").font(.headline)
                if !model.hasTrialTMDB, model.trialInvite != nil {
                    Button("Enable TMDB Metadata…") { showingSetup = true }
                }
            case .locked:
                TrialKeychainUnlockView()
            case .expired:
                Text("Your trial has ended").font(.headline)
            }
            Text("After 30 days, add your own AllDebrid, Real-Debrid or TorBox account in Settings → Connections to continue playing debrid sources. An OMDb key is optional for additional ratings. Personal connections and downloads are kept.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .sheet(isPresented: $showingSetup) {
            if let client = model.trialInvite {
                InviteSetupView(client: client)
            }
        }
        .task { model.refreshTrial() }
    }
}

/// No Keychain operation that asks for authentication runs until the user presses this.
struct TrialKeychainUnlockView: View {
    @Environment(AppModel.self) private var model
    @State private var working = false
    @State private var declined = false

    var body: some View {
        VStack(spacing: 8) {
            Text("Unlock trial access").font(.headline)
            Text(declined ? "Trial access is still locked." : "macOS may ask once to unlock your trial.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button(working ? "Unlocking…" : "Unlock Keychain") {
                guard !working else { return }
                working = true
                let access = model.trialAccess
                Task {
                    let allowed = await Task.detached { access.unlockCredentials() }.value
                    declined = !allowed
                    model.refreshTrial()
                    working = false
                }
            }
            .disabled(working)
            .buttonStyle(.glassProminent)
        }
    }
}

struct InviteSetupView: View {
    let client: TrialInviteClient
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @FocusState private var codeFocused: Bool
    @State private var pending = false
    @State private var failure: TrialInviteClient.Failure?
    var inline = false

    var body: some View {
        VStack(spacing: 16) {
            TextField("Invite code", text: $code)
                .font(.title2)
                .multilineTextAlignment(.center)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .accessibilityLabel("Invite code")
                .focused($codeFocused)
                .disabled(pending)
                .padding(.horizontal, 18)
                .frame(minHeight: 56)
                .background(.background, in: .rect(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(codeFocused ? Color.accentColor : Color.secondary.opacity(0.25),
                                      lineWidth: codeFocused ? 2 : 1)
                        .allowsHitTesting(false)
                }
                .onSubmit { if canSubmit { redeem() } }
            // Reserve two lines so feedback never moves the input or Continue.
            Text(failure.map(errorMessage) ?? " ")
                .font(.callout)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
                .opacity(failure == nil ? 0 : 1)
                .accessibilityHidden(failure == nil)
            Button(action: redeem) {
                HStack(spacing: 8) {
                    if pending { ProgressView().controlSize(.small) }
                    Text("Continue").frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(!canSubmit)
            if !inline {
                Button("Cancel", role: .cancel) { dismiss() }.disabled(pending)
            }
        }
        .frame(maxWidth: 400)
        .padding(inline ? 8 : 24)
        .onChange(of: code) { _, _ in failure = nil }
        .interactiveDismissDisabled(pending)
    }

    private var canSubmit: Bool {
        !pending && !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func errorMessage(_ failure: TrialInviteClient.Failure) -> LocalizedStringKey {
        switch failure {
        case .invalidInvite: "That invite code isn’t valid."
        case .keychain: "The trial couldn’t be saved to your Keychain."
        case .unavailable: "Trial setup is unavailable. Try again in a moment."
        }
    }

    private func redeem() {
        guard canSubmit else { return }
        let enteredCode = code
        pending = true
        failure = nil
        Task {
            defer { pending = false }
            do {
                try await client.redeem(enteredCode, into: model.trialAccess)
                model.refreshTrial()
                code = ""
                if !inline { dismiss() }
            } catch {
                failure = error as? TrialInviteClient.Failure ?? .unavailable
            }
        }
    }
}
#endif
