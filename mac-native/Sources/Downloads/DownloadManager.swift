import Foundation
import JellyfinAPI
import Observation

struct DownloadRecord: Codable, Identifiable {

    enum Status: String, Codable {
        case queued
        case downloading
        case paused
        case done
        case failed
    }

    /// The Jellyfin item ID.
    var id: String
    var item: BaseItemDto
    var fileName: String
    var status: Status
    var bytes: Int64
    var total: Int64
    var failure: String?
}

/// Saves original-quality copies of videos for offline playback.
@MainActor
@Observable
final class DownloadManager: NSObject {

    static let shared = DownloadManager()

    private(set) var records: [DownloadRecord] = []
    /// Fraction complete for active downloads.
    private(set) var progress: [String: Double] = [:]

    @ObservationIgnored
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    @ObservationIgnored
    private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored
    private var pending: Set<String> = []
    @ObservationIgnored
    private var resumeData: [String: Data] = [:]
    @ObservationIgnored
    private var libraries: [String: Library] = [:]

    /// Downloads that run at once; the rest wait in the queue.
    private var maximumActive: Int { min(4, max(1, Prefs.int(Prefs.simultaneousDownloads, default: 2))) }

    nonisolated static let directory: URL = {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        let directory = base.appending(path: "Reelfin/Downloads", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    private static var indexURL: URL { directory.appending(path: "index.json") }

    override private init() {
        super.init()

        if let data = try? Data(contentsOf: Self.indexURL),
           let saved = try? JSONDecoder().decode([DownloadRecord].self, from: data)
        {
            // A download interrupted by quitting starts over when resumed.
            records = saved.map { record in
                var record = record
                if record.status == .downloading || record.status == .queued { record.status = .paused }
                if record.status == .done, !FileManager.default.fileExists(atPath: Self.directory.appending(path: record.fileName).path) {
                    record.status = .failed
                    record.failure = "The downloaded file is missing."
                }
                return record
            }
        }
    }

    // MARK: Queries

    func record(for itemID: String?) -> DownloadRecord? {
        guard let itemID else { return nil }
        return records.first { $0.id == itemID }
    }

    /// The saved file for a finished download.
    func localURL(for itemID: String?) -> URL? {
        guard let record = record(for: itemID), record.status == .done else { return nil }
        let url = Self.directory.appending(path: record.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func artworkURL(for itemID: String) -> URL? {
        let url = Self.directory.appending(path: "\(itemID).jpg")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var totalBytes: Int64 { records.filter { $0.status == .done }.reduce(0) { $0 + $1.bytes } }

    // MARK: Actions

    /// Whether `item` holds other videos (a series, season, collection or folder).
    static func isContainer(_ item: BaseItemDto) -> Bool {
        switch item.type {
        case .series, .season, .boxSet, .folder, .collectionFolder, .playlist: true
        default: false
        }
    }

    /// Queues every video inside a series, season, collection or folder.
    /// Returns how many were added.
    @discardableResult
    func downloadAll(in container: BaseItemDto, library: Library) async -> Int {
        guard let id = container.id else { return 0 }

        let children: [BaseItemDto]
        switch container.type {
        case .series:
            children = (try? await library.episodes(of: id, seasonID: nil)) ?? []
        case .season:
            children = (try? await library.episodes(of: container.seriesID ?? id, seasonID: id)) ?? []
        default:
            children = (try? await library.items(parentID: id, types: [.movie, .episode, .video], limit: 2000).items) ?? []
        }

        let new = children.filter { $0.isPlayable && record(for: $0.id) == nil }
        for child in new { download(child, library: library) }
        return new.count
    }

    /// Queues `item`. Loads the full item first when it lacks media sources.
    func download(_ item: BaseItemDto, library: Library) {
        guard item.isPlayable, let id = item.id, record(for: id) == nil, !pending.contains(id) else { return }
        pending.insert(id)

        Task {
            defer { pending.remove(id) }
            var full = item
            if full.mediaSources?.first == nil, let loaded = try? await library.item(id) { full = loaded }

            let container = full.mediaSources?.first?.container?.split(separator: ",").first.map(String.init) ?? "mkv"
            let ext = container.allSatisfy { $0.isLetter || $0.isNumber } ? container : "mkv"
            let total = Int64(full.mediaSources?.first?.size ?? 0)

            guard record(for: id) == nil else { return }
            records.append(DownloadRecord(
                id: id, item: full, fileName: "\(id).\(ext)", status: .queued, bytes: 0, total: total
            ))
            libraries[id] = library
            save()

            if let free = try? Self.directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage, total > 0, free < total
            {
                fail(id, "Not enough free space on this Mac.")
                return
            }

            pump()
            await cacheArtwork(for: full, library: library)
        }
    }

    /// Starts more downloads after the simultaneous limit was raised.
    func settingsChanged() { pump() }

    func pause(_ id: String) {
        guard let task = tasks.removeValue(forKey: id) else {
            // Waiting in the queue: just take it out of the queue.
            if record(for: id)?.status == .queued { update(id) { $0.status = .paused } }
            return
        }
        update(id) { $0.status = .paused }
        task.cancel { [weak self] data in
            Task { @MainActor in self?.resumeData[id] = data }
        }
        pump()
    }

    func pauseAll() {
        for record in records where record.status == .queued { update(record.id) { $0.status = .paused } }
        for id in Array(tasks.keys) { pause(id) }
    }

    func resumeAll(library: Library) {
        for record in records where record.status == .paused || record.status == .failed {
            resume(record.id, library: library)
        }
    }

    func resume(_ id: String, library: Library) {
        guard let record = record(for: id), record.status == .paused || record.status == .failed else { return }
        libraries[id] = library
        update(id) {
            $0.status = .queued
            $0.failure = nil
        }
        pump()
    }

    func remove(_ id: String) {
        tasks.removeValue(forKey: id)?.cancel()
        resumeData[id] = nil
        progress[id] = nil
        if let record = record(for: id) {
            try? FileManager.default.removeItem(at: Self.directory.appending(path: record.fileName))
        }
        try? FileManager.default.removeItem(at: Self.directory.appending(path: "\(id).jpg"))
        records.removeAll { $0.id == id }
        save()
        pump()
    }

    func removeAll(_ ids: [String]) {
        for id in ids { remove(id) }
    }

    // MARK: Internals

    /// Starts queued downloads while there is room.
    private func pump() {
        for record in records where record.status == .queued {
            guard tasks.count < maximumActive else { return }
            guard let library = libraries[record.id] else {
                update(record.id) { $0.status = .paused }
                continue
            }
            update(record.id) { $0.status = .downloading }
            start(record.id, library: library)
        }
    }

    private func start(_ id: String, library: Library) {
        guard let record = record(for: id) else { return }

        let task: URLSessionDownloadTask
        if let data = resumeData.removeValue(forKey: id) {
            task = session.downloadTask(withResumeData: data)
        } else {
            guard let url = library.streamURL(for: record.item, playSessionID: UUID().uuidString) else {
                fail(id, "This item has no downloadable video.")
                return
            }
            task = session.downloadTask(with: url)
        }
        task.taskDescription = "\(id)|\(record.fileName)"
        tasks[id] = task
        task.resume()
    }

    private func cacheArtwork(for item: BaseItemDto, library: Library) async {
        guard let id = item.id, let url = library.landscapeURL(for: item, width: 640),
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 4_000_000,
              record(for: id) != nil
        else { return }
        try? data.write(to: Self.directory.appending(path: "\(id).jpg"), options: .atomic)
    }

    private func update(_ id: String, _ change: (inout DownloadRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        change(&records[index])
        save()
    }

    private func fail(_ id: String, _ message: String) {
        tasks[id] = nil
        progress[id] = nil
        update(id) {
            $0.status = .failed
            $0.failure = message
        }
        pump()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: Self.indexURL, options: .atomic)
    }

    fileprivate func finished(_ id: String, bytes: Int64, status: Int, problem: String?) {
        tasks[id] = nil
        progress[id] = nil
        guard let record = record(for: id) else { return }

        if let problem {
            fail(id, problem)
        } else if record.total > 0, bytes != record.total {
            try? FileManager.default.removeItem(at: Self.directory.appending(path: record.fileName))
            fail(id, "Incomplete download (HTTP \(status), \(bytes) of \(record.total) bytes).")
        } else {
            update(id) {
                $0.status = .done
                $0.bytes = bytes
                $0.failure = nil
            }
            pump()
        }
    }

    fileprivate func failed(_ id: String, error: Error) {
        guard tasks[id] != nil else { return } // paused or removed
        if let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            resumeData[id] = data
        }
        fail(id, error.localizedDescription)
    }

    fileprivate func advanced(_ id: String, written: Int64, expected: Int64) {
        guard tasks[id] != nil else { return }
        let total = expected > 0 ? expected : (record(for: id)?.total ?? 0)
        if total > 0 { progress[id] = min(1, Double(written) / Double(total)) }
    }
}

extension DownloadManager: URLSessionDownloadDelegate {

    private nonisolated static func parts(_ task: URLSessionTask) -> (id: String, fileName: String)? {
        guard let parts = task.taskDescription?.split(separator: "|", maxSplits: 1), parts.count == 2 else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let (id, fileName) = Self.parts(downloadTask) else { return }

        // The temporary file is deleted when this method returns, so move it now.
        let response = downloadTask.response as? HTTPURLResponse
        let status = response?.statusCode ?? 0
        let bytes = Int64((try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        var problem: String?

        if !(status == 200 || status == 206) || bytes == 0 || response?.mimeType?.hasPrefix("text/") == true
            || response?.mimeType == "application/json"
        {
            problem = "The server did not return the video (HTTP \(status))."
        } else {
            let destination = Self.directory.appending(path: fileName)
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.moveItem(at: location, to: destination)
            } catch {
                problem = "Couldn't save the file. \(error.localizedDescription)"
            }
        }

        Task { @MainActor in self.finished(id, bytes: bytes, status: status, problem: problem) }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, (error as NSError).code != NSURLErrorCancelled, let (id, _) = Self.parts(task) else { return }
        Task { @MainActor in self.failed(id, error: error) }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let (id, _) = Self.parts(downloadTask) else { return }
        Task { @MainActor in self.advanced(id, written: totalBytesWritten, expected: totalBytesExpectedToWrite) }
    }
}
