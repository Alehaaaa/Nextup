#if os(macOS)
import AppKit
import Foundation
import NextupKit

/// Clean on the next launch, before constructing stores or loading defaults.
@MainActor
enum MacLocalReset {
    static let marker = "nextup.resetOnNextLaunch.v1"

    static func applyIfPending() throws {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: marker), let domain = Bundle.main.bundleIdentifier else { return }
        let fm = FileManager.default
        // All directories are relative to Nextup's own App Sandbox.
        let dirs: [(FileManager.SearchPathDirectory, String)] = [
            (.applicationSupportDirectory, "Nextup"),
            (.applicationSupportDirectory, "Downloads"),
            (.documentDirectory, "Downloads"),
            (.documentDirectory, "Logs"),
            (.cachesDirectory, "Responses"),
        ]
        let containerMarker = "/Library/Containers/\(domain)/Data/"
        let targets = try dirs.map { root, leaf in
            guard let base = fm.urls(for: root, in: .userDomainMask).first else {
                throw CocoaError(.fileWriteNoPermission)
            }
            let target = base.appendingPathComponent(leaf, isDirectory: true).standardizedFileURL
            // Refuse to erase anything if an unsandboxed build or redirected directory resolves
            // to an account's actual Documents, Downloads or Application Support.
            guard target.resolvingSymlinksInPath().path.contains(containerMarker) else {
                throw CocoaError(.fileWriteNoPermission)
            }
            return target
        }
        #if NEXTUP_MAC_TRIAL
        guard AppModel.makeTrialAccess().resetAccess() else {
            throw CocoaError(.fileWriteNoPermission)
        }
        #endif
        try AppModel.personalKeychain().removeAll()
        for url in targets where fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        URLCache.shared.removeAllCachedResponses()
        defaults.removePersistentDomain(forName: domain)
        defaults.synchronize()
    }

    static func relaunch() async throws {
        UserDefaults.standard.set(true, forKey: marker)
        UserDefaults.standard.synchronize()
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.addsToRecentItems = false
        _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
        NSApp.terminate(nil)
    }
}
#endif
