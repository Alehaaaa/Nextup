#if os(macOS) && canImport(Sparkle)
import Sparkle
import SwiftUI

/// The signed appcast URL and trusted public key are injected together for a Mac edition.
/// Unconfigured local builds never fall back to another edition’s update feed.
@MainActor
final class MacUpdateChannel: ObservableObject {
    static let shared: MacUpdateChannel? = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: value), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, url.fragment == nil,
              let encoded = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: encoded)?.count == 32 else { return nil }
        return MacUpdateChannel()
    }()

    @Published private(set) var canCheckForUpdates = false
    private let controller: SPUStandardUpdaterController
    private var observation: NSKeyValueObservation?

    private init() {
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, update in
            let canCheck = update.newValue ?? false
            Task { @MainActor in self?.canCheckForUpdates = canCheck }
        }
    }

    func check() { controller.checkForUpdates(nil) }
}

struct MacUpdateButton: View {
    var body: some View {
        if let channel = MacUpdateChannel.shared {
            MacUpdateAction(channel: channel)
        }
    }
}

private struct MacUpdateAction: View {
    @ObservedObject var channel: MacUpdateChannel

    var body: some View {
        Button("Check for Updates…", action: channel.check)
            .disabled(!channel.canCheckForUpdates)
    }
}
#endif
