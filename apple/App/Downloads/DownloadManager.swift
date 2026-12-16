import Foundation
import Observation
import NextupKit

/// One movie or episode saved to the device.
struct DownloadRecord: Codable, Identifiable, Hashable {
    enum State: String, Codable { case queued, downloading, paused, finished, failed }

    var item: MediaItem
    var season: Int?
    var episode: Int?
    var episodeTitle: String?
    var remoteURL: URL
    var filename: String
    var state: State = .queued
    var receivedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var error: String?
    var addedAt = Date()
    /// Nil for older downloads, manual downloads, and files copied in through Files/Finder.
    var automatic: Bool?
    /// This item was requested using Best Source, so retry can resolve a new link.
    var usesBestSource: Bool?
    var needsNewSource: Bool?
    var watchedSince: Date?
    var automaticFile: DownloadFileIdentity?
    /// Session task while it runs (not meaningful across launches; re-matched by URL).
    var taskID: Int?

    /// Same key as playback, so resume positions are shared with streaming.
    var id: String { item.playbackKey(season: season, episode: episode) }

    var fraction: Double { totalBytes > 0 ? min(1, max(0, Double(receivedBytes) / Double(totalBytes))) : 0 }

    var episodeCode: String? {
        guard let season, let episode else { return nil }
        return Episode.formatCode(season: season, episode: episode)
    }

    var displayTitle: String {
        guard let season, let episode else { return item.title }
        return Episode.formatLine(season: season, episode: episode, title: episodeTitle)
    }
}

/// Only remove the original automatic file, not a replacement someone copied to the same path.
struct DownloadFileIdentity: Codable, Hashable {
    let volume: UInt64
    let inode: UInt64
    let size: Int64
    let modifiedAt: Date

    init?(_ url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let volume = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber, inode.uint64Value != 0,
              let bytes = attributes[.size] as? NSNumber,
              let modifiedAt = attributes[.modificationDate] as? Date else { return nil }
        self.volume = volume.uint64Value
        self.inode = inode.uint64Value
        self.size = bytes.int64Value
        self.modifiedAt = modifiedAt
    }
}

/// A show that keeps its next few episodes on the device (set on the show's page).
struct AutoDownloadRule: Codable, Hashable, Identifiable {
    var item: MediaItem
    var count: Int
    var id: String { item.id }
}

/// Background downloads with `URLSession`: they keep going when the app is in the background or
/// closed, and finished files play offline with the system player.
@MainActor
@Observable
final class DownloadManager {
    #if NEXTUP_MAC_TRIAL
    static let sessionIdentifier = (Bundle.main.bundleIdentifier ?? "com.alehaaaa.nextup.native.trial") + ".downloads"
    #else
    static let sessionIdentifier = "com.alehaaaa.nextup.downloads"
    #endif

    private(set) var records: [DownloadRecord] = []
    @ObservationIgnored private let defaults: DefaultsStore
    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private let delegate = DownloadDelegate()
    @ObservationIgnored private var resumeData: [String: Data] = [:]
    private(set) var resolving: Set<String> = []
    private let budgetKey = "nextup.downloads.auto-budget"
    private let cleanupKey = "nextup.downloads.auto-cleanup"
    /// Device-local. Manual downloads are never blocked by this budget, but occupy it.
    var automaticBudgetGB = 0 {
        didSet { defaults.defaults.set(automaticBudgetGB, forKey: budgetKey); automaticHold = nil }
    }
    var removesWatchedAutomatic = false {
        didSet {
            defaults.defaults.set(removesWatchedAutomatic, forKey: cleanupKey)
            if !removesWatchedAutomatic, oldValue {
                for index in records.indices { records[index].watchedSince = nil }
                save()
            }
        }
    }
    enum AutomaticHold: Equatable {
        case budget, disk
        var message: String {
            switch self {
            case .budget: return String(localized: "Automatic downloads are waiting for space in your download budget.")
            case .disk: return String(localized: "Automatic downloads are waiting for free device storage.")
            }
        }
    }
    private(set) var automaticHold: AutomaticHold?
    @ObservationIgnored var backgroundCompletion: (() -> Void)?
    /// Set from Settings → Downloads; applied per request, so running downloads keep their setting.
    @ObservationIgnored var allowsCellular = true
    private let key = "nextup.downloads.v1"
    private let autoKey = "nextup.downloads.auto.v1"
    /// Shows that keep their next episodes downloaded, by title id.
    private(set) var autoRules: [String: AutoDownloadRule] = [:]
    /// Called for every new download, so the app can keep the title's page for offline use.
    @ObservationIgnored var onStart: (@MainActor (DownloadRecord) -> Void)?
    /// Called (after a short pause) when files appear in or vanish from the Downloads folder.
    @ObservationIgnored var onFolderChange: (@MainActor () -> Void)?
    @ObservationIgnored private var folderWatcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var folderChangeTask: Task<Void, Never>?
    /// Untracked files that are copies of a download already on the device; not matched again.
    @ObservationIgnored private(set) var duplicateFiles: Set<String> = []

    init(defaults: DefaultsStore) {
        self.defaults = defaults
        automaticBudgetGB = defaults.defaults.integer(forKey: budgetKey)
        removesWatchedAutomatic = defaults.defaults.bool(forKey: cleanupKey)
        records = defaults.load([DownloadRecord].self, key: key) ?? []
        autoRules = defaults.load([String: AutoDownloadRule].self, key: autoKey) ?? [:]
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.allowsCellularAccess = true
        delegate.manager = self
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        reconcile()
        watchFolder()
    }

    #if os(macOS)
    func stopForLocalReset() {
        folderChangeTask?.cancel()
        folderWatcher?.cancel()
        onFolderChange = nil
        onStart = nil
        delegate.manager = nil
        session.invalidateAndCancel()
    }
    #endif

    // MARK: Folder sync

    /// Video files in the Downloads folder that no download knows: copied in with the Files app
    /// (or Finder), or renamed there.
    func untrackedFiles() -> [URL] {
        let known = Set(records.map(\.filename))
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.fileSizeKey],
                                                                 options: [.skipsHiddenFiles])) ?? []
        return files.filter {
            let name = $0.lastPathComponent
            return FilePicker.isVideo(name) && !known.contains(name) && !duplicateFiles.contains(name)
        }
    }

    /// Adds a file found in the folder as a finished download. A file whose download is already
    /// tracked takes over that download when its own file is gone (it was renamed).
    func adopt(file: URL, item: MediaItem, season: Int?, episode: Int?, episodeTitle: String? = nil) {
        let name = file.lastPathComponent
        let values = try? file.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        var record = DownloadRecord(item: item, season: season, episode: episode, episodeTitle: episodeTitle,
                                    remoteURL: file, filename: name)
        record.state = .finished
        record.receivedBytes = size
        record.totalBytes = size
        record.addedAt = values?.creationDate ?? Date()
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            let existing = records[index]
            let existingFile = Self.folder.appendingPathComponent(existing.filename)
            guard existing.state == .finished, !FileManager.default.fileExists(atPath: existingFile.path) else {
                duplicateFiles.insert(name)
                return
            }
            records[index].filename = name
            records[index].totalBytes = size
            records[index].receivedBytes = size
            // A file adopted from the folder is always safe from automatic cleanup.
            records[index].automatic = nil
            records[index].automaticFile = nil
            records[index].watchedSince = nil
        } else {
            records.insert(record, at: 0)
        }
        save()
    }

    /// Drops finished downloads whose file was deleted by hand, and keeps sizes in step with the
    /// files. Returns how many downloads were dropped.
    @discardableResult
    func refreshFromFolder() -> Int {
        var dropped = 0
        var changed = false
        for record in records where record.state == .finished {
            let url = Self.folder.appendingPathComponent(record.filename)
            guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
                resumeData[record.id] = nil
                records.removeAll { $0.id == record.id }
                dropped += 1
                changed = true
                continue
            }
            if Int64(size) != record.totalBytes {
                update(record.id, persist: false) { $0.totalBytes = Int64(size); $0.receivedBytes = Int64(size) }
                changed = true
            }
        }
        let present = Set((try? FileManager.default.contentsOfDirectory(atPath: Self.folder.path)) ?? [])
        duplicateFiles.formIntersection(present)
        if changed { save() }
        return dropped
    }

    /// Watches the folder itself, so files added or removed while the app is open show up at once.
    private func watchFolder() {
        let descriptor = open(Self.folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.folderChanged() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        folderWatcher = source
    }

    private func folderChanged() {
        // A copy into the folder fires many events; wait until it settles.
        folderChangeTask?.cancel()
        folderChangeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.onFolderChange?()
        }
    }

    // MARK: Queries

    func record(for id: String) -> DownloadRecord? { records.first { $0.id == id } }

    func matchingRecord(_ item: MediaItem, season: Int?, episode: Int?) -> DownloadRecord? {
        records.first { $0.season == season && $0.episode == episode && $0.item.isSameTitle(as: item) }
    }

    func localURL(for id: String) -> URL? {
        guard let record = record(for: id), record.state == .finished else { return nil }
        let url = Self.folder.appendingPathComponent(record.filename)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func downloadedEpisodes(of item: MediaItem) -> [DownloadRecord] {
        records.filter { $0.item.id == item.id && $0.season != nil }
    }

    /// Titles with at least one finished file, newest first, for the offline library.
    var library: [DownloadRecord] {
        var seen = Set<String>()
        return records
            .filter { $0.state == .finished }
            .sorted { $0.addedAt > $1.addedAt }
            .filter { seen.insert($0.item.id).inserted }
    }

    var active: [DownloadRecord] { records.filter { $0.state != .finished } }

    // MARK: Actions

    @discardableResult
    func start(url: URL, item: MediaItem, season: Int?, episode: Int?, episodeTitle: String?, filename: String?,
               sizeBytes: Int64? = nil, automatic: Bool = false, usesBestSource: Bool = false) -> Bool {
        let id = item.playbackKey(season: season, episode: episode)
        let existing = record(for: id)
        if let existing, existing.state == .finished {
            if !automatic { keepDownload(id) }
            return false
        }
        if automatic, matchingRecord(item, season: season, episode: episode) != nil { return false }
        let base = Self.safeFilename(for: item, season: season, episode: episode,
                                     original: filename ?? url.lastPathComponent)
        let name = existing?.filename ?? unusedFilename(base)
        var record = DownloadRecord(item: item, season: season, episode: episode, episodeTitle: episodeTitle,
                                    remoteURL: url, filename: name)
        record.automatic = automatic ? true : nil
        record.usesBestSource = usesBestSource ? true : nil
        record.totalBytes = max(0, sizeBytes ?? 0)
        guard canStart(record) else { return false }
        if let existing { cancelTask(existing) }
        resumeData[id] = nil
        records.removeAll { $0.id == id }
        enqueue(&record, resume: nil)
        records.insert(record, at: 0)
        save()
        onStart?(record)
        return true
    }

    private func enqueue(_ record: inout DownloadRecord, resume: Data?) {
        let task = resume.map { session.downloadTask(withResumeData: $0) }
            ?? session.downloadTask(with: request(for: record.remoteURL))
        task.taskDescription = record.id
        record.taskID = task.taskIdentifier
        record.state = .downloading
        record.error = nil
        record.needsNewSource = nil
        if resume == nil { record.receivedBytes = 0 }
        task.resume()
    }

    private func unusedFilename(_ filename: String, excluding id: String? = nil) -> String {
        let reserved = Set(records.filter { $0.id != id }.map { $0.filename.lowercased() })
        let stem = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var name = filename
        var index = 2
        while reserved.contains(name.lowercased()) ||
                FileManager.default.fileExists(atPath: Self.folder.appendingPathComponent(name).path) {
            name = "\(stem) (\(index)).\(ext)"
            index += 1
        }
        return name
    }

    private func committedSizes(excluding id: String) -> [Int64] {
        records.filter { $0.id != id }.compactMap { record in
            switch record.state {
            case .finished: return max(record.totalBytes, record.receivedBytes)
            case .downloading, .queued, .paused:
                return OfflineQueuePolicy.reservation(expected: record.totalBytes, received: record.receivedBytes)
            case .failed: return nil
            }
        }
    }

    private func canStart(_ record: DownloadRecord) -> Bool {
        guard record.automatic == true else { return true }
        let bytes = OfflineQueuePolicy.reservation(expected: record.totalBytes, received: record.receivedBytes)
        if !OfflineQueuePolicy.fits(bytes, committed: committedSizes(excluding: record.id), budgetGB: automaticBudgetGB) {
            automaticHold = .budget
            return false
        }
        if !OfflineQueuePolicy.hasDiskSpace(for: max(bytes - record.receivedBytes, 0), free: Self.availableBytes) {
            automaticHold = .disk
            return false
        }
        automaticHold = nil
        return true
    }

    // MARK: Auto-download

    /// How many upcoming episodes this show keeps downloaded; 0 when it doesn't.
    func autoDownloadCount(for id: String) -> Int { autoRules[id]?.count ?? 0 }

    func setAutoDownload(_ item: MediaItem, count: Int) {
        if count > 0 { autoRules[item.id] = AutoDownloadRule(item: item, count: count) } else { autoRules[item.id] = nil }
        defaults.save(autoRules, key: autoKey)
    }

    func pause(_ id: String) {
        guard let record = record(for: id), record.state == .downloading || record.state == .queued,
              let taskID = record.taskID else { return }
        // Change state before asking URLSession; late progress/errors cannot undo the pause.
        update(id) { $0.state = .paused }
        session.getAllTasks { tasks in
            guard let task = tasks.first(where: { $0.taskIdentifier == taskID && $0.taskDescription == id })
                    as? URLSessionDownloadTask else { return }
            task.cancel { data in
                Task { @MainActor in
                    guard let paused = self.record(for: id), paused.state == .paused, paused.taskID == taskID else { return }
                    self.resumeData[id] = data
                    self.update(id) { $0.taskID = nil }
                }
            }
        }
    }

    func needsFreshSource(for id: String) -> Bool {
        guard let record = record(for: id), record.usesBestSource == true else { return false }
        return record.needsNewSource == true || (record.state == .failed && resumeData[id] == nil)
    }

    func beginResolving(_ id: String) -> DownloadRecord? {
        guard let record = record(for: id), record.state == .failed || record.state == .paused,
              resolving.insert(id).inserted else { return nil }
        return record
    }

    func endResolving(_ id: String) { resolving.remove(id) }

    func resume(_ id: String) {
        guard let record = record(for: id), record.state == .paused || record.state == .failed,
              !resolving.contains(id) else { return }
        resumeRecord(record)
    }

    func resumeWithFreshSource(_ expected: DownloadRecord, resolved: ResolvedStream) {
        guard let record = record(for: expected.id), record == expected else { return }
        var updated = record
        updated.remoteURL = resolved.url
        updated.totalBytes = max(0, resolved.sizeBytes ?? 0)
        updated.receivedBytes = 0
        resumeData[record.id] = nil
        resumeRecord(updated)
    }

    func resolutionFailed(_ expected: DownloadRecord) {
        guard let record = record(for: expected.id), record == expected else { return }
        update(record.id) {
            $0.state = .failed
            $0.error = String(localized: "A fresh source couldn’t be opened. Try again or choose a different source.")
            $0.needsNewSource = true
        }
    }

    private func resumeRecord(_ record: DownloadRecord) {
        guard canStart(record) else {
            update(record.id) { $0.state = .failed; $0.error = automaticHold?.message }
            return
        }
        var updated = record
        enqueue(&updated, resume: resumeData.removeValue(forKey: record.id))
        update(record.id) { $0 = updated }
    }

    func keepDownload(_ id: String) {
        guard record(for: id)?.automatic == true else { return }
        update(id) { $0.automatic = nil; $0.automaticFile = nil; $0.watchedSince = nil }
    }

    /// Start the retention clock when we first see it watched. Former/manual downloads have no
    /// automatic provenance and are never candidates. Retain anything replaced outside Nextup.
    func cleanWatchedAutomatic(now: Date = Date(), isWatched: (DownloadRecord) -> Bool) {
        guard removesWatchedAutomatic else { return }
        var changed = false
        for record in records where record.automatic == true && record.state == .finished {
            if !isWatched(record) {
                if record.watchedSince != nil {
                    update(record.id, persist: false) { $0.watchedSince = nil }
                    changed = true
                }
                continue
            }
            let url = Self.folder.appendingPathComponent(record.filename)
            guard let identity = record.automaticFile, DownloadFileIdentity(url) == identity else {
                keepDownload(record.id)
                continue
            }
            guard OfflineQueuePolicy.cleanupIsDue(watchedSince: record.watchedSince, now: now) else {
                if record.watchedSince == nil {
                    update(record.id, persist: false) { $0.watchedSince = now }
                    changed = true
                }
                continue
            }
            do {
                try FileManager.default.removeItem(at: url)
                records.removeAll { $0.id == record.id }
                changed = true
            } catch {
                Log.error("Automatic download cleanup: \(Log.describe(error))", "downloads")
            }
        }
        if changed { save() }
    }

    func delete(_ id: String) {
        guard let record = record(for: id) else { return }
        if record.state == .finished {
            try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(record.filename))
        }
        cancelTask(record)
        resumeData[id] = nil
        records.removeAll { $0.id == id }
        save()
    }

    func deleteAll(of item: MediaItem) {
        for record in records where record.item.id == item.id { delete(record.id) }
    }

    private func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.allowsCellularAccess = allowsCellular
        request.allowsExpensiveNetworkAccess = allowsCellular
        return request
    }

    /// Space the finished files take.
    var usedBytes: Int64 {
        records.filter { $0.state == .finished }.reduce(0) { $0 + max($1.totalBytes, $1.receivedBytes) }
    }

    /// Free space on the device, for the Downloads footer.
    static var availableBytes: Int64? {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    func isQueued(_ id: String) -> Bool { record(for: id) != nil }

    // MARK: Delegate callbacks

    private func running(_ id: String, taskID: Int) -> DownloadRecord? {
        guard let record = record(for: id), record.state == .downloading, record.taskID == taskID else { return nil }
        return record
    }

    fileprivate func progress(id: String, taskID: Int, received: Int64, total: Int64) {
        guard let record = running(id, taskID: taskID) else { return }
        let size = OfflineQueuePolicy.reservation(expected: total > 0 ? total : record.totalBytes, received: received)
        if record.automatic == true, !OfflineQueuePolicy.fits(size, committed: committedSizes(excluding: id), budgetGB: automaticBudgetGB) {
            automaticHold = .budget
            cancelTask(record)
            failed(id: id, taskID: taskID, message: AutomaticHold.budget.message)
            return
        }
        update(id, persist: false) {
            $0.receivedBytes = received
            if total > 0 { $0.totalBytes = total }
        }
    }

    fileprivate func finished(id: String, taskID: Int, file: URL) {
        defer { try? FileManager.default.removeItem(at: file) }
        guard let record = running(id, taskID: taskID) else { return }
        guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0 else {
            failed(id: id, taskID: taskID, message: String(localized: "The downloaded file was empty. Try another source."))
            return
        }
        if record.automatic == true,
           !OfflineQueuePolicy.fits(Int64(size), committed: committedSizes(excluding: id), budgetGB: automaticBudgetGB) {
            automaticHold = .budget
            failed(id: id, taskID: taskID, message: AutomaticHold.budget.message)
            return
        }
        let name = unusedFilename(record.filename, excluding: id)
        let destination = Self.folder.appendingPathComponent(name)
        do {
            try FileManager.default.moveItem(at: file, to: destination)
            let identity = record.automatic == true ? DownloadFileIdentity(destination) : nil
            update(id) {
                $0.filename = name; $0.state = .finished; $0.taskID = nil
                $0.totalBytes = Int64(size); $0.receivedBytes = Int64(size); $0.automaticFile = identity
            }
        } catch {
            failed(id: id, taskID: taskID, message: error.localizedDescription)
        }
    }

    fileprivate func failed(id: String, taskID: Int, message: String, resumeData data: Data? = nil, freshSource: Bool = false) {
        guard running(id, taskID: taskID) != nil else { return }
        resumeData[id] = freshSource ? nil : data
        update(id) {
            $0.state = .failed; $0.error = message; $0.taskID = nil; $0.needsNewSource = freshSource ? true : nil
        }
    }

    fileprivate func sessionFinishedEvents() {
        backgroundCompletion?()
        backgroundCompletion = nil
    }

    // MARK: Plumbing

    /// Documents/Downloads: on iPhone and iPad it shows in the Files app (On My iPhone → Nextup →
    /// Downloads), so files can be copied in or deleted there and the app follows.
    static let folder: URL = {
        let fm = FileManager.default
        let url = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        // Earlier versions kept downloads out of sight in Application Support: move them over once.
        let old = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads", isDirectory: true)
        if let leftovers = try? fm.contentsOfDirectory(at: old, includingPropertiesForKeys: nil) {
            for file in leftovers where !fm.fileExists(atPath: url.appendingPathComponent(file.lastPathComponent).path) {
                try? fm.moveItem(at: file, to: url.appendingPathComponent(file.lastPathComponent))
            }
            if (try? fm.contentsOfDirectory(atPath: old.path))?.isEmpty == true { try? fm.removeItem(at: old) }
        }
        // Re-creatable from the user's services, so keep it out of iCloud backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
        return url
    }()

    static func safeFilename(for item: MediaItem, season: Int?, episode: Int?, original: String) -> String {
        let ext = (original as NSString).pathExtension.isEmpty ? "mp4" : (original as NSString).pathExtension
        var base = item.title
        if let season, let episode { base += " " + Episode.formatCode(season: season, episode: episode) }
        let cleaned = base.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: " ")
        return "\(cleaned).\(ext)"
    }

    private func update(_ id: String, persist: Bool = true, _ change: (inout DownloadRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        change(&records[index])
        if persist { save() }
    }

    private func save() { defaults.save(records, key: key) }

    private func cancelTask(_ record: DownloadRecord) {
        guard let taskID = record.taskID else { return }
        let id = record.id
        session.getAllTasks { tasks in
            tasks.filter { $0.taskIdentifier == taskID && $0.taskDescription == id }.forEach { $0.cancel() }
        }
    }

    /// After a relaunch: tasks still running in the session keep their records "downloading";
    /// records that lost their task become paused so the user can resume them.
    private func reconcile() {
        let initial = records.filter { $0.state == .downloading || $0.state == .queued }
        session.getAllTasks { tasks in
            Task { @MainActor in
                for record in initial {
                    guard self.record(for: record.id)?.taskID == record.taskID,
                          self.record(for: record.id)?.state == record.state else { continue }
                    let running = tasks.contains { $0.taskDescription == record.id && $0.taskIdentifier == record.taskID }
                    if !running { self.update(record.id) { $0.state = .paused; $0.taskID = nil } }
                }
            }
        }
    }
}

/// URLSession calls back on its own queue; everything is forwarded to the main actor.
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    weak var manager: DownloadManager?

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription else { return }
        let taskID = downloadTask.taskIdentifier
        Task { @MainActor [weak manager] in
            manager?.progress(id: id, taskID: taskID, received: totalBytesWritten, total: totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        let taskID = downloadTask.taskIdentifier
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let code = http.statusCode
            let message = String(localized: "Server returned \(code)")
            let fresh = [401, 403, 404, 410, 416].contains(code)
            Task { @MainActor [weak manager] in
                manager?.failed(id: id, taskID: taskID, message: message, freshSource: fresh)
            }
            return
        }
        if let mime = downloadTask.response?.mimeType?.lowercased(),
           ["text/html", "application/xhtml+xml", "application/json", "application/problem+json"].contains(mime) {
            let message = String(localized: "The server didn’t return a video. Try another source.")
            Task { @MainActor [weak manager] in
                manager?.failed(id: id, taskID: taskID, message: message, freshSource: true)
            }
            return
        }
        // The temporary file is deleted when this method returns, so move it first.
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: staged)
        } catch {
            let message = error.localizedDescription
            Task { @MainActor [weak manager] in manager?.failed(id: id, taskID: taskID, message: message) }
            return
        }
        Task { @MainActor [weak manager] in
            guard let manager else { try? FileManager.default.removeItem(at: staged); return }
            manager.finished(id: id, taskID: taskID, file: staged)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = task.taskDescription else { return }
        let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let taskID = task.taskIdentifier
        let message = error.localizedDescription
        Task { @MainActor [weak manager] in
            manager?.failed(id: id, taskID: taskID, message: message, resumeData: data)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor [weak manager] in manager?.sessionFinishedEvents() }
    }
}
