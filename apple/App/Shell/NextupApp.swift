import Combine
import SwiftUI
import NextupKit

#if os(iOS)
import UIKit

/// Lets background downloads finish while the app is suspended or closed.
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var pendingBackgroundCompletion: (() -> Void)?

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == DownloadManager.sessionIdentifier else { completionHandler(); return }
        Self.pendingBackgroundCompletion = completionHandler
        NotificationCenter.default.post(name: .nextupBackgroundSessionEvents, object: nil)
    }
}

extension Notification.Name {
    static let nextupBackgroundSessionEvents = Notification.Name("nextup.backgroundSessionEvents")
}
#endif

@main
struct NextupApp: App {
    @State private var model: AppModel
    @State private var sync: SyncController
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @State private var resetLaunchWarning = false
    #endif
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    init() {
        // Keep the shared session's compressed artwork responses on disk; the artwork store
        // separately bounds decoded images and coalesces in-flight requests.
        URLCache.shared = URLCache(memoryCapacity: 96 << 20, diskCapacity: 768 << 20)
        #if os(macOS)
        do {
            try MacLocalReset.applyIfPending()
        } catch {
            _resetLaunchWarning = State(initialValue: true)
        }
        #endif
        Log.start(header: Self.logHeader)
        #if os(iOS)
        CrashReports.shared.start()
        #endif
        let model = AppModel()
        #if NEXTUP_MAC_TRIAL
        // Upgrade path for installs that activated before Welcome saved completion itself.
        // Reset clears this flag and leaves the trial needing the original invite, not active.
        if !UserDefaults.standard.bool(forKey: RootView.welcomeCompletedKey) {
            model.refreshTrial()
            if case .active = model.trialStatus {
                UserDefaults.standard.set(true, forKey: RootView.welcomeCompletedKey)
            }
        }
        #endif
        _model = State(initialValue: model)
        _sync = State(initialValue: SyncController(model: model))
        XRayFeature.register(model: model)
        #if os(macOS) && canImport(Sparkle)
        _ = MacUpdateChannel.shared
        #endif
    }

    private static var logHeader: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))"
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return "version \(version) · \(ProcessInfo.processInfo.operatingSystemVersionString) · \(machine)"
    }

    @MainActor
    private func prepareDefaultProviders() async {
        if await model.providers.installDefaultsIfNeeded() > 0 { model.providersChanged() }
    }

    private var mainContent: some View {
        RootView()
            .environment(model)
            .environment(sync)
            .task { await prepareDefaultProviders() }
            #if os(macOS)
            // Restore a synced profile before seeding its default catalog.
            .task(id: sync.isConnected ? sync.lastSync?.timeIntervalSinceReferenceDate ?? -1 : 0) {
                if !sync.isConnected || sync.lastSync != nil {
                    await model.installCinemetaIfNeeded()
                }
            }
            #endif
            #if NEXTUP_MAC_TRIAL
            .task {
                while !Task.isCancelled {
                    model.refreshTrial()
                    guard (try? await Task.sleep(for: .seconds(15))) != nil else { break }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { model.refreshTrial() }
            }
            #endif
            // Sync when the app opens, comes back, or goes away.
            .task {
                // Files added to or deleted from the Downloads folder (Files app) since last time.
                await model.syncDownloadsFolder()
                await sync.syncNow()
                // Watched status everywhere comes from the full Trakt history.
                await model.refreshWatchedHistory()
                // Shows set to keep their next episodes: queue whatever became due elsewhere.
                await model.topUpAllAutoDownloads()
            }
            .task(id: model.accountsRevision) { model.scheduleManualHistory() }
            .onChange(of: scenePhase) { _, phase in
                #if os(macOS)
                guard !UserDefaults.standard.bool(forKey: MacLocalReset.marker) else { return }
                #endif
                if phase != .inactive { Task { await sync.syncNow() } }
                if phase == .active {
                    model.scheduleManualHistory()
                    Task {
                        await model.syncDownloadsFolder()
                        await model.refreshWatchedHistory()
                        await model.topUpAllAutoDownloads()
                    }
                    Task { await prepareDefaultProviders() }
                    #if os(macOS)
                    if !sync.isConnected || sync.lastSync != nil {
                        Task { await model.installCinemetaIfNeeded() }
                    }
                    #endif
                }
                #if os(iOS)
                if phase == .active { Task { await model.updates.checkAutomatically() } }
                #endif
            }
            #if os(iOS)
            .task { await model.updates.checkAutomatically() }
            .onReceive(NotificationCenter.default.publisher(for: .nextupBackgroundSessionEvents)) { _ in
                model.downloads.backgroundCompletion = AppDelegate.pendingBackgroundCompletion
                AppDelegate.pendingBackgroundCompletion = nil
            }
            .task {
                // Relaunched by the system for download events before any UI existed.
                if let pending = AppDelegate.pendingBackgroundCompletion {
                    model.downloads.backgroundCompletion = pending
                    AppDelegate.pendingBackgroundCompletion = nil
                }
            }
            #endif
            #if os(macOS)
            .background {
                NextupWindowReader { SettingsWindowLink.shared.registerMain($0) }
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            .alert("Reset Incomplete", isPresented: $resetLaunchWarning) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Nextup couldn’t remove all local data. Quit and reopen Nextup to retry.")
            }
            #endif
            .preferredColorScheme(.dark)
            .tint(Theme.accent)
    }

    var body: some Scene {
        #if os(macOS)
        Window("Nextup", id: "nextup.main") {
            mainContent
                .handlesExternalEvents(preferring: [WidgetEdition.eventPrefix], allowing: [WidgetEdition.eventPrefix])
        }
        .handlesExternalEvents(matching: [WidgetEdition.eventPrefix])
        .defaultSize(width: 1280, height: 800)
        .commands {
            #if canImport(Sparkle)
            CommandGroup(after: .appInfo) { MacUpdateButton() }
            #endif
            NextupCommands()
            PlaybackCommands()
            CommandGroup(replacing: .appSettings) { OpenSettingsCommand() }
        }

        // A regular window rather than a Settings scene: the Settings scene's centred preference
        // toolbar put the back button of inner pages on a row of its own.
        Window("Settings", id: SettingsWindow.id) {
            MacSettingsView()
                .background {
                    NextupWindowReader { SettingsWindowLink.shared.registerSettings($0) }
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
                .environment(model)
                .environment(sync)
                .preferredColorScheme(.dark)
                // System accent and plain buttons, like the system's own settings.

        }
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 860, height: 640)
        .defaultLaunchBehavior(.suppressed)
        #else
        WindowGroup { mainContent }
        #endif
    }
}

#if os(macOS)
struct NextupCommands: Commands {
    @FocusedValue(\.sectionSelection) private var selection

    var body: some Commands {
        CommandMenu("Go") {
            ForEach(Array(AppSection.allCases.filter { $0 != .settings }.enumerated()), id: \.element) { index, section in
                Button(section.title) { selection?.wrappedValue = section }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
        }
    }
}

struct SectionSelectionKey: FocusedValueKey {
    typealias Value = Binding<AppSection>
}

extension FocusedValues {
    var sectionSelection: Binding<AppSection>? {
        get { self[SectionSelectionKey.self] }
        set { self[SectionSelectionKey.self] = newValue }
    }
}
#endif
