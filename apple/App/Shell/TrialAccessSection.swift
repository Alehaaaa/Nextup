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
                Button("Set Up Trial Access…") { showingSetup = true }
            case .active(let end):
                Text("Trial ends \(end.formatted(date: .abbreviated, time: .shortened))").font(.headline)
            case .expired:
                Text("Your trial has ended").font(.headline)
            }
            Text("After 30 days, add your own AllDebrid, Real-Debrid or TorBox account in Settings → Connections to continue playing debrid sources. An OMDb key is optional for additional ratings. Personal connections and downloads are kept.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .sheet(isPresented: $showingSetup) { TrialSetupView() }
        .task { model.refreshTrial() }
    }
}

private struct TrialSetupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var debrid = ""
    @State private var omdb = ""
    @State private var failed = false

    var body: some View {
        Form {
            SecureField("Pilot AllDebrid key", text: $debrid)
            SecureField("Pilot OMDb key (optional)", text: $omdb)
            if failed {
                Text("Trial access could not be saved. Make sure your Keychain is available.")
                    .foregroundStyle(.red)
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Start 30-Day Trial") {
                    let activated = model.trialAccess.activate(allDebrid: debrid, omdb: omdb)
                    debrid = ""
                    omdb = ""
                    model.refreshTrial()
                    if activated { dismiss() } else { failed = true }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(debrid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(minWidth: 480)
    }
}
#endif
