import SwiftUI
import NextupKit

// MARK: Trakt

struct TraktSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var attempt: UUID?
    @State private var code: TraktDeviceCode?
    @State private var message: String?

    private var needsReconnect: Bool {
        model.trakt.requiresReauthorization || (model.trakt.isSignedIn && model.traktHistoryStatus == .reconnect)
    }

    var body: some View {
        let _ = model.accountsRevision
        Section {
            if attempt != nil {
                if let code {
                    Text("Open Trakt and enter this code. Keep this screen open until Trakt approves it.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text(code.user_code)
                        .font(.system(.title, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                    HStack {
                        Button("Copy Code") { Clipboard.copy(code.user_code) }.buttonStyle(.bordered)
                        if let url = URL(string: code.verification_url), url.scheme == "https",
                           let host = url.host, host == "trakt.tv" || host.hasSuffix(".trakt.tv") {
                            Button("Open Trakt") { openURL(url) }.buttonStyle(.borderedProminent)
                        }
                    }
                    ProgressView("Waiting for approval…")
                } else {
                    ProgressView("Connecting…")
                }
                Button("Cancel") { clearAttempt() }
            } else if needsReconnect {
                LabeledContent("Status", value: "Reconnect required")
                Button("Reconnect Trakt") { begin() }
                Button("Sign Out", role: .destructive) { signOut() }
            } else if model.trakt.isSignedIn {
                switch model.traktHistoryStatus {
                case .notChecked, .syncing:
                    LabeledContent("Status", value: "Connecting…")
                    ProgressView("Syncing watched history…")
                case .synced:
                    LabeledContent("Status", value: "Connected")
                    LabeledContent("Watched History") {
                        let history = model.watchedHistory.trakt
                        Text("\(history.movies.count) movies · \(history.shows.count) shows")
                    }
                case .failed:
                    LabeledContent("Status", value: "Sync failed")
                    Text("Nextup couldn’t download your Trakt history. Try syncing again.")
                        .font(.footnote).foregroundStyle(.secondary)
                case .reconnect: EmptyView()
                }
                ManualHistorySyncRows(tracker: .trakt)
                Button("Sync History Now") { Task { await model.refreshWatchedHistory(force: true) } }
                    .disabled(model.traktHistoryStatus == .syncing)
                Button("Sign Out", role: .destructive) { signOut() }
            } else {
                Button("Connect Trakt") { begin() }
            }
            if let message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            Toggle("Hide Watched in Discovery", isOn: Binding(get: { model.preferences.hideWatchedInDiscovery },
                                                               set: { model.preferences.hideWatchedInDiscovery = $0 }))
        } footer: {
            Text("Connect Trakt to sync watched history, Continue Watching, and lists.")
        }
        .task(id: model.accountsRevision) {
            guard model.trakt.isSignedIn, !needsReconnect else { return }
            clearAttempt()
            await model.refreshWatchedHistory()
        }
        .task(id: attempt) {
            if let attempt { await connect(attempt) }
        }
    }

    private func begin() {
        message = nil
        code = nil
        attempt = UUID()
    }

    private func clearAttempt() {
        attempt = nil
        code = nil
    }

    private func signOut() {
        clearAttempt()
        message = nil
        model.trakt.signOut()
        model.traktConnectionChanged()
        Task { await model.refreshWatchedHistory() }
    }

    private func connect(_ id: UUID) async {
        func fail(_ text: String) {
            guard attempt == id, !Task.isCancelled else { return }
            clearAttempt()
            message = text
        }
        do {
            // A saved session may have arrived via sync since the button was shown.
            if model.trakt.isSignedIn, !needsReconnect {
                clearAttempt()
                return
            }
            let challenge = try await model.trakt.requestDeviceCode()
            guard attempt == id, !Task.isCancelled else { return }
            code = challenge
            var interval = max(challenge.interval, 5)
            let deadline = Date().addingTimeInterval(TimeInterval(challenge.expires_in))
            while !Task.isCancelled, attempt == id {
                guard Date().addingTimeInterval(TimeInterval(interval)) < deadline else {
                    fail(String(localized: "The code expired. Try connecting again."))
                    return
                }
                try await Task.sleep(for: .seconds(interval))
                guard attempt == id else { return }
                switch try await model.trakt.poll(deviceCode: challenge.device_code) {
                case .authorized:
                    guard !Task.isCancelled, attempt == id else { return }
                    clearAttempt()
                    model.traktConnectionChanged()
                    Task {
                        async let history: Void = model.refreshWatchedHistory(force: true)
                        await model.refreshTraktLists()
                        await history
                    }
                    return
                case .pending: continue
                case .slowDown: interval += 5
                case .expired: fail(String(localized: "The code expired. Try connecting again.")); return
                case .denied: fail(String(localized: "Access was denied on Trakt.")); return
                }
            }
        } catch is CancellationError {
            return
        } catch {
            if let error = error as? TraktAuthorizationError {
                fail(error.localizedDescription)
            } else {
                fail(String(localized: "Couldn’t connect to Trakt. Try again."))
            }
        }
    }
}

// MARK: Simkl

struct SimklSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var pin: SimklClient.PIN?
    @State private var signedIn = false
    @State private var message: String?
    @State private var polling: Task<Void, Never>?

    var body: some View {
        Section {
            if signedIn {
                LabeledContent("Status", value: "Connected")
                ManualHistorySyncRows(tracker: .simkl)
                Button("Sign Out", role: .destructive) {
                    model.simkl.signOut()
                    model.accountsChanged()
                    signedIn = false
                }
            } else if let pin {
                LabeledContent("Code") {
                    Text(pin.user_code).font(.title2.monospaced().weight(.bold)).textSelection(.enabled)
                }
                Button("Copy Code") { Clipboard.copy(pin.user_code) }
                Button("Open simkl.com/pin") { openURL(URL(string: pin.verification_url ?? "https://simkl.com/pin")!) }
                HStack { ProgressView(); Text("Waiting for approval…").foregroundStyle(.secondary) }
            } else {
                Button("Connect Simkl") { start() }
            }
        } footer: {
            Text(message ?? "Scrobbles what you watch and adds your Simkl lists to Home and Discover.")
        }
        .onAppear { signedIn = model.simkl.isSignedIn }
        // Sync can bring an account in while this page is open.
        .onChange(of: model.accountsRevision) { signedIn = model.simkl.isSignedIn }
        .onDisappear { polling?.cancel() }
    }

    private func start() {
        message = nil
        polling?.cancel()
        polling = Task {
            do {
                let pin = try await model.simkl.requestPIN()
                self.pin = pin
                let interval = UInt64(max(pin.interval ?? 5, 3))
                let deadline = Date().addingTimeInterval(TimeInterval(pin.expires_in ?? 900))
                while Date() < deadline, !Task.isCancelled {
                    try await Task.sleep(nanoseconds: interval * 1_000_000_000)
                    if (try? await model.simkl.poll(code: pin.user_code)) == true {
                        signedIn = true
                        self.pin = nil
                        model.accountsChanged()
                        return
                    }
                }
                self.pin = nil
                if !Task.isCancelled { message = "The code expired. Try again." }
            } catch is CancellationError {
            } catch {
                message = error.localizedDescription
            }
        }
    }
}


private struct ManualHistorySyncRows: View {
    @Environment(AppModel.self) private var model
    let tracker: HistoryTracker

    var body: some View {
        let pending = model.manualHistoryStatus(for: tracker)
        if pending.count > 0 {
            LabeledContent("Pending Watch Edits") { Text(pending.count.formatted()) }
            if pending.blocked {
                Text("The tracker didn’t confirm the whole batch. Your changes are still saved in Nextup.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Retry Pending Edits") { model.scheduleManualHistory(after: .zero, retryBlocked: true) }
            } else {
                Text("Saved in Nextup. Edits sync in batches when the tracker is reachable.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        if pending.held > 0 {
            Text("Edits from a previous connection won’t be sent to this account.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if model.manualHistoryStorageFailed {
            Text("Nextup couldn’t save its pending tracker edits to disk yet. It will try again.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
