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
                Text("Private pilot access includes AllDebrid and can include OMDb ratings.")
                if model.trialInvite != nil {
                    Button("Redeem Invite…") { showingSetup = true }
                } else {
                    Text("Invite activation isn’t configured in this build.").foregroundStyle(.secondary)
                }
            case .active(let end):
                Text("Trial ends \(end.formatted(date: .abbreviated, time: .shortened))").font(.headline)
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

private struct InviteSetupView: View {
    let client: TrialInviteClient
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var verification: TrialInviteClient.Verification?
    @State private var pending = false
    @State private var failure: TrialInviteClient.Failure?

    var body: some View {
        Form {
            if let verification {
                Text("Send this pairing code privately to the person who set up your trial. Keep this window open until they’ve approved this Mac.")
                Text(verification.pairingCode).font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            } else {
                SecureField("Invite code", text: $code)
                Text("This private pilot requires approval for this Mac.").foregroundStyle(.secondary)
            }
            if let failure {
                switch failure {
                case .invalidInvite: Text("That invite code isn’t valid.").foregroundStyle(.red)
                case .needsApproval: Text("This Mac hasn’t been approved yet, or the approval expired.").foregroundStyle(.red)
                case .keychain: Text("The trial could not be saved to your Keychain.").foregroundStyle(.red)
                case .unavailable: Text("Trial setup is temporarily unavailable. Try again later.").foregroundStyle(.red)
                }
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.disabled(pending)
                if let verification {
                    Button("Activate Trial") { redeem(verification) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(pending)
                } else {
                    Button("Continue") {
                        do {
                            let session = try client.begin(code)
                            verification = session
                            code = ""
                            failure = nil
                        } catch {
                            failure = error as? TrialInviteClient.Failure ?? .unavailable
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(24)
        .frame(minWidth: 480)
        .interactiveDismissDisabled(pending)
    }

    private func redeem(_ verification: TrialInviteClient.Verification) {
        pending = true
        failure = nil
        Task {
            defer { pending = false }
            do {
                try await client.redeem(verification, into: model.trialAccess)
                model.refreshTrial()
                dismiss()
            } catch {
                failure = error as? TrialInviteClient.Failure ?? .unavailable
            }
        }
    }
}
#endif
