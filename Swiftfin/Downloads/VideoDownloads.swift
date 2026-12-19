//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import Combine
import FactoryKit
import Foundation
import JellyfinAPI
import UIKit

struct SavedVideo: Codable, Identifiable {
    let id: UUID
    let server: String
    let user: String
    let itemID: String
    var item: BaseItemDto
    var bytes: Int64 = 0
    var failure: String?
    var modified: Date?
    var pendingTicks: Int?

    var title: String {
        [item.seriesName, item.name].compactMap(\.self).joined(separator: " · ")
    }

    var file: URL {
        let ext = item.mediaSources?.first?.container?.split(separator: ",").first.map(String.init) ?? "video"
        let safe = ext.allSatisfy { $0.isLetter || $0.isNumber } ? ext : "video"
        return Self.root.appendingPathComponent(id.uuidString).appendingPathExtension(safe)
    }

    static let root = URL.applicationSupportDirectory.appendingPathComponent("OriginalVideos", isDirectory: true)

    func belongs(to session: UserSession) -> Bool {
        server == session.server.id && user == session.user.id
    }
}

@MainActor
final class DownloadAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == VideoDownloads.identifier else {
            completionHandler()
            return
        }

        VideoDownloads.shared.reconnect(completionHandler)
    }
}

@MainActor
final class VideoDownloads: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = VideoDownloads()
    static let identifier = "com.ratedcounsel.swiftfin.duo.originals"
    private let index = SavedVideo.root.appendingPathComponent("library.json")
    private weak var session: UserSession?
    private var completion: (() -> Void)?
    private var available = false
    private var syncing = Set<UUID>()
    @Published
    private var videos: [SavedVideo] = []
    @Published
    private(set) var progress: [UUID: Double] = [:]
    @Published
    var message: String?
    @Published
    private(set) var paused = Set<UUID>()
    private var tasks: [UUID: URLSessionDownloadTask] = [:]
    private lazy var transfers: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.allowsCellularAccess = false
        config.httpMaximumConnectionsPerHost = 2
        config.sessionSendsLaunchEvents = true
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    var library: [SavedVideo] {
        guard let session else { return [] }

        return videos.filter { $0.belongs(to: session) }
    }

    override private init() {
        super.init()
        do {
            var root = SavedVideo.root
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try root.setResourceValues(values)
            if FileManager.default.fileExists(atPath: index.path) {
                videos = try JSONDecoder().decode([SavedVideo].self, from: Data(contentsOf: index))
            }
        } catch {
            message = error.localizedDescription
            return
        }
        available = true
        Task {
            let existing = await transfers.allTasks
            for case let task as URLSessionDownloadTask in existing {
                guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)),
                      videos.contains(where: { $0.id == id && $0.bytes == 0 })
                else {
                    task.cancel()
                    continue
                }

                tasks[id] = task
                if task.state == .suspended { paused.insert(id) }
            }
            for i in videos.indices where tasks[videos[i].id] == nil && videos[i].failure == nil {
                let size = try? videos[i].file.resourceValues(forKeys: [.fileSizeKey]).fileSize
                videos[i].bytes = Int64(size ?? 0)
                if videos[i].bytes == 0 { videos[i].failure = "Download interrupted. Try again." }
            }
            save()
        }
    }

    func reconnect(_ handler: @escaping () -> Void) {
        completion = handler
        _ = transfers
    }

    func activate(_ session: UserSession?) {
        self.session = session
        objectWillChange.send()
        syncProgress()
    }

    @discardableResult
    private func save() -> Bool {
        do {
            try JSONEncoder().encode(videos).write(to: index, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func start(_ item: BaseItemDto) {
        guard available, let session, let itemID = item.id, item.canBeDownloaded,
              item.type == .movie || item.type == .episode, !item.isLiveStream,
              let source = item.mediaSources?.first, let token = session.client.accessToken,
              let url = session.client.url(with: Paths.getDownload(itemID: itemID))
        else {
            message = "This item is unavailable for download."
            return
        }
        guard !library.contains(where: { $0.itemID == itemID }) else { return }

        if let size = source.size, let free = try? SavedVideo.root
            .resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey]
            )
            .volumeAvailableCapacityForImportantUsage, size > free
        {
            message = "Free up space before downloading this video."
            return
        }
        var request = URLRequest(url: url)
        request.setValue("MediaBrowser Token=\"\(token)\"", forHTTPHeaderField: "Authorization")
        var local = item
        var original = source
        original.mediaStreams = source.mediaStreams?.filter { $0.isExternal != true }
        original.transcodingURL = nil
        original.openToken = nil
        original.requiredHTTPHeaders = nil
        original.path = nil
        local.path = nil
        local.mediaSources = [original]
        local.mediaStreams = original.mediaStreams
        let video = SavedVideo(id: UUID(), server: session.server.id, user: session.user.id, itemID: itemID, item: local)
        videos.insert(video, at: 0)
        guard save() else { videos.removeFirst()
            return
        }

        let task = transfers.downloadTask(with: request)
        task.taskDescription = video.id.uuidString
        tasks[video.id] = task
        task.resume()
    }

    /// Queues every movie and episode inside a series, season or collection.
    /// The background session runs two transfers at a time; the rest wait.
    /// Returns how many downloads were added.
    func startAll(in container: BaseItemDto) async -> Int {
        guard available, let session, let id = container.id else { return 0 }

        var parameters = Paths.GetItemsParameters()
        parameters.userID = session.user.id
        parameters.parentID = id
        parameters.isRecursive = true
        parameters.includeItemTypes = [.movie, .episode]
        parameters.fields = [.mediaSources, .mediaStreams, .canDownload, .overview]
        parameters.sortBy = [.parentIndexNumber, .indexNumber, .sortName]
        parameters.enableUserData = true

        do {
            let items = try await session.client.send(Paths.getItems(parameters: parameters)).value.items ?? []
            guard session === self.session else { return 0 }

            let before = library.count
            // `start` puts each new download first, so add in reverse to list them in order.
            for item in items.reversed() where !library.contains(where: { $0.itemID == item.id }) {
                start(item)
            }
            let added = library.count - before
            // One summary instead of a message per skipped item.
            message = added == 0 && !items.isEmpty && before == library.count && items.contains(where: { item in
                !library.contains(where: { $0.itemID == item.id })
            }) ? "Some videos are unavailable for download." : nil
            return added
        } catch {
            message = error.localizedDescription
            return 0
        }
    }

    func togglePause(_ id: UUID) {
        guard let task = tasks[id] else { return }

        if paused.remove(id) != nil {
            task.resume()
        } else {
            task.suspend()
            paused.insert(id)
        }
    }

    func remove(_ video: SavedVideo) {
        guard library.contains(where: { $0.id == video.id }) else { return }
        guard Container.shared.mediaPlayerManager().currentSession?.playbackItem?.url != video.file else {
            message = "Close the player before removing this download."
            return
        }

        do {
            if FileManager.default.fileExists(atPath: video.file.path) {
                try FileManager.default.removeItem(at: video.file)
            }
            tasks.removeValue(forKey: video.id)?.cancel()
            progress[video.id] = nil
            paused.remove(video.id)
            videos.removeAll { $0.id == video.id }
            save()
        } catch { message = error.localizedDescription }
    }

    func retry(_ video: SavedVideo) async {
        guard let session, video.belongs(to: session) else { return }

        do {
            let entry = try await session.getFullItem(video.item)
            guard session === self.session, let item = entry.value,
                  library.contains(where: { $0.id == video.id }) else { return }

            remove(video)
            start(item)
        } catch { message = error.localizedDescription }
    }

    func resolve(_ id: UUID, intent: PlaybackIntent, profile: PlaybackProfile, session: UserSession) throws -> MediaPlayerItem {
        guard let video = library.first(where: { $0.id == id && $0.itemID == intent.item.id }),
              video.belongs(to: session), video.bytes > 0, FileManager.default.fileExists(atPath: video.file.path),
              let source = video.item.mediaSources?.first else { throw ErrorMessage("Download unavailable") }

        var config = intent.configuration
        config.prepare(for: video.item, source: source, profile: profile)
        config.finish(source: source, initialSource: source)
        return MediaPlayerItem(
            baseItem: video.item, mediaSource: source, playSessionID: UUID().uuidString, url: video.file,
            configuration: config, deviceProfile: profile.deviceProfile(
                configuration: config,
                maxBitrate: Int(Int32.max),
                mediaSource: source
            ),
            chapters: [], temporaryFiles: PlaybackTemporaryFiles(accessToken: nil), previewImageProvider: nil
        )
    }

    func record(_ id: UUID, ticks: Int?, stopped: Bool) {
        guard let ticks, ticks > 0, let i = videos.firstIndex(where: { $0.id == id }) else { return }

        var data = videos[i].item.userData ?? UserItemDataDto(key: videos[i].itemID)
        data.playbackPositionTicks = ticks
        if stopped, let runtime = videos[i].item.runTimeTicks, runtime > 0, ticks >= runtime - 20_000_000 {
            data.playbackPositionTicks = 0
        }
        videos[i].item.userData = data
        videos[i].pendingTicks = ticks
        videos[i].modified = Date()
        save()
        if stopped { syncProgress() }
    }

    func syncProgress() {
        guard let session else { return }

        for video in library where video.pendingTicks != nil && syncing.insert(video.id).inserted {
            Task {
                defer { syncing.remove(video.id) }
                do {
                    let remote = try await session.client.send(Paths.getItemUserData(itemID: video.itemID, userID: session.user.id)).value
                    guard self.session === session, let i = videos.firstIndex(where: { $0.id == video.id }),
                          videos[i].modified == video.modified else { return }

                    if let last = remote.lastPlayedDate, let local = video.modified, last > local {
                        videos[i].item.userData = remote
                    } else {
                        var info = PlaybackStopInfo()
                        info.itemID = video.itemID
                        info.mediaSourceID = video.item.mediaSources?.first?.id
                        info.positionTicks = video.pendingTicks
                        try await session.send(Paths.reportPlaybackStopped(info))
                    }
                    guard let current = videos.firstIndex(where: { $0.id == video.id }),
                          videos[current].modified == video.modified else { return }

                    videos[current].pendingTicks = nil
                    save()
                } catch {
                    // Retain the position until the next foreground or connection event.
                }
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        MainActor.assumeIsolated {
            guard let id = downloadTask.taskDescription.flatMap(UUID.init(uuidString:)), tasks[id] != nil else { return }

            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite :
                Int64(videos.first(where: { $0.id == id })?.item.mediaSources?.first?.size ?? 0)
            guard expected > 0 else { return }

            let fraction = min(1, Double(totalBytesWritten) / Double(expected))
            if fraction - (progress[id] ?? 0) >= 0.005 { progress[id] = fraction }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        MainActor.assumeIsolated {
            guard let i = videos.firstIndex(where: { $0.id.uuidString == downloadTask.taskDescription }) else { return }

            defer { save() }
            do {
                let bytes = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                let response = downloadTask.response as? HTTPURLResponse
                guard response?.statusCode == 200, bytes > 0,
                      response?.mimeType?.hasPrefix("text/") != true,
                      response?.mimeType != "application/json",
                      videos[i].item.mediaSources?.first?.size.map({ $0 <= 0 || $0 == bytes }) ?? true
                else {
                    videos[i].failure = "Jellyfin did not return the complete original video."
                    return
                }

                try FileManager.default.moveItem(at: location, to: videos[i].file)
                videos[i].bytes = Int64(bytes)
                videos[i].failure = nil
            } catch { videos[i].failure = error.localizedDescription }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)) else { return }

            tasks[id] = nil
            progress[id] = nil
            paused.remove(id)
            if let error, let i = videos.firstIndex(where: { $0.id == id && $0.bytes == 0 }) {
                videos[i].failure = error.localizedDescription
                save()
            }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            completion?()
            completion = nil
        }
    }
}
