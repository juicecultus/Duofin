import Foundation
import JellyfinAPI
import MPVUI
import Network
import Observation

/// Owns the mpv player, the play queue and progress reporting to the server.
@MainActor
@Observable
final class PlayerModel {

    /// A 30-second network cache keeps short skips inside buffered data.
    let player = MPVPlayer(configuration: .init(
        cache: .init(maximumBytes: 96 * 1024 * 1024, maximumBackBytes: 64 * 1024 * 1024),
        initialBufferSeconds: .milliseconds(250),
        networkCacheSeconds: .seconds(30)
    ))

    private(set) var item: BaseItemDto?
    private(set) var queue: [BaseItemDto] = []
    private(set) var errorMessage: String?

    /// An intro, recap, preview or credits range the playhead is inside.
    struct SkipOffer: Equatable {
        var title: String
        var end: Duration
    }

    private(set) var skipOffer: SkipOffer?
    /// Scrubbing previews for the current video, when the server has them.
    private(set) var trickplay: Trickplay?
    private(set) var audioDelay = 0.0
    private(set) var subtitleDelay = 0.0

    @ObservationIgnored
    private var segments: [MediaSegmentDto] = []
    @ObservationIgnored
    private var skippedSegments: Set<String> = []

    var chapters: [MPVChapter] { player.mediaInformation.chapters }
    var currentChapter: MPVChapter? {
        guard let index = player.currentChapterIndex, chapters.indices.contains(index) else { return nil }
        return chapters[index]
    }

    @ObservationIgnored
    private var library: Library?
    @ObservationIgnored
    private var sessionID = ""
    @ObservationIgnored
    private var monitor: Task<Void, Never>?
    @ObservationIgnored
    private var didStart = false
    @ObservationIgnored
    private var currentURL: URL?
    @ObservationIgnored
    private let pathMonitor = NWPathMonitor()
    @ObservationIgnored
    private var wasOffline = false

    init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(online: online) }
        }
        pathMonitor.start(queue: .global(qos: .utility))
    }

    /// mpv's own reconnect backs off for up to a minute after an outage. When the
    /// network returns and playback is still waiting, reopen the stream where it stopped.
    private func networkChanged(online: Bool) {
        guard online else {
            wasOffline = true
            return
        }
        guard wasOffline else { return }
        wasOffline = false

        Task {
            // Let DHCP and DNS settle before the request.
            try? await Task.sleep(for: .seconds(2))
            guard item != nil, didStart, let url = currentURL,
                  player.bufferStatus.isBuffering || player.state == .buffering || player.state == .loading
            else { return }

            player.load(url, autoPlay: !player.isPaused, startTime: player.position)
        }
    }

    var isPaused: Bool { player.isPaused }
    var isMuted: Bool { player.isMuted }
    var isBuffering: Bool { player.bufferStatus.isBuffering || player.state == .loading }
    var hasNext: Bool { !queue.isEmpty }

    // MARK: Picture in picture

    var supportsPictureInPicture: Bool { player.pictureInPicture.isSupported }
    /// True while the video floats in its own window and the library is usable behind it.
    var isInPictureInPicture: Bool {
        player.pictureInPicture.isActive || player.pictureInPicture.isTransitioning
    }

    func togglePictureInPicture() {
        guard item != nil else { return }
        let controller = player.pictureInPicture
        // Returning from the floating window brings the full player back.
        controller.restoreUserInterface = { true }
        controller.toggle()
    }

    // MARK: Lifecycle

    func play(_ item: BaseItemDto, library: Library, queue: [BaseItemDto] = [], fromBeginning: Bool = false) {
        finishCurrent()

        self.library = library
        self.queue = queue
        self.item = item
        errorMessage = nil
        sessionID = UUID().uuidString
        didStart = false

        // A saved copy plays from disk, so it works offline and never buffers.
        guard let url = DownloadManager.shared.localURL(for: item.id) ?? library.streamURL(for: item, playSessionID: sessionID) else {
            errorMessage = "This item has no playable video."
            return
        }

        currentURL = url
        segments = []
        skippedSegments = []
        skipOffer = nil
        audioDelay = 0
        subtitleDelay = 0
        trickplay = Trickplay(item: item, library: library)
        if let id = item.id {
            Task {
                let loaded = await library.segments(of: id)
                if self.item?.id == id { segments = loaded }
            }
            // Cards carry a trimmed item; the full one has the preview manifest.
            if trickplay == nil {
                Task {
                    guard let full = try? await library.item(id), self.item?.id == id else { return }
                    trickplay = Trickplay(item: full, library: library)
                }
            }
        }
        NowPlaying.activate(self)
        applyPreferences()

        var start = fromBeginning ? nil : item.resumePosition
        if let position = start {
            let rewind = Duration.seconds(Prefs.int(Prefs.resumeRewind, default: 0))
            start = position > rewind ? position - rewind : .zero
        }
        player.load(url, autoPlay: true, startTime: start)
        player.setPlaybackRate(Prefs.double(Prefs.defaultSpeed, default: 1))
        startMonitoring()
    }

    func playNext() {
        guard let library, !queue.isEmpty else { return }
        var rest = queue
        let next = rest.removeFirst()
        play(next, library: library, queue: rest, fromBeginning: true)
    }

    func close() {
        trickplay = nil
        NowPlaying.deactivate(self)
        skipOffer = nil
        if player.pictureInPicture.isActive { player.pictureInPicture.stop() }
        finishCurrent()
        item = nil
        queue = []
        errorMessage = nil
        updateWakeLock()
    }

    /// Stops playback and reports the final position for the current item.
    private func finishCurrent() {
        monitor?.cancel()
        monitor = nil

        if let library, let id = item?.id, didStart {
            let ended = player.state == .ended
            let position = ended ? player.duration : player.position
            let session = sessionID
            Task { await library.reportStop(itemID: id, sessionID: session, position: position) }

            if ended, Prefs.bool(Prefs.downloadWatchedCleanup, default: false) {
                DownloadManager.shared.remove(id)
            }
        }
        player.stop()
    }

    // MARK: Controls

    func togglePlayback() {
        guard item != nil else { return }
        player.togglePlayback()
        report()
        Task { [weak self] in
            // The player flips its paused flag a moment after the request.
            try? await Task.sleep(for: .milliseconds(200))
            self?.updateWakeLock()
        }
    }

    func skip(by offset: Duration) {
        guard item != nil else { return }
        player.seek(by: offset)
    }

    func seek(to position: Duration) {
        guard item != nil else { return }
        player.seek(to: position)
    }

    func toggleMute() { player.toggleMute() }

    func skipSegment() {
        guard let offer = skipOffer else { return }
        seek(to: offer.end)
        skipOffer = nil
    }

    func seek(to chapter: MPVChapter) { seek(to: chapter.startTime) }
    func nextChapter() { player.nextChapter() }
    func previousChapter() { player.previousChapter() }

    func setAudioDelay(_ seconds: Double) {
        audioDelay = (seconds * 10).rounded() / 10
        player.setAudioDelay(.milliseconds(Int(audioDelay * 1000)))
    }

    func setSubtitleDelay(_ seconds: Double) {
        subtitleDelay = (seconds * 10).rounded() / 10
        player.setSubtitleDelay(.milliseconds(Int(subtitleDelay * 1000)))
    }

    /// Shows a skip button inside a segment, or skips by itself when set to.
    private func updateSkipOffer() {
        let mode = Prefs.SegmentMode(rawValue: Prefs.string(Prefs.segmentMode)) ?? .ask
        guard mode != .off, didStart else {
            skipOffer = nil
            return
        }
        let position = player.position

        for segment in segments {
            guard let type = segment.type, let title = Prefs.segmentTitle(type),
                  let startTicks = segment.startTicks, let endTicks = segment.endTicks else { continue }
            let start = Duration(ticks: startTicks), end = Duration(ticks: endTicks)
            guard position >= start, position < end - .seconds(1) else { continue }

            if mode == .skip, let id = segment.id, !skippedSegments.contains(id) {
                skippedSegments.insert(id)
                // Credits at the very end hand over to the next episode instead.
                seek(to: end)
                skipOffer = nil
                return
            }
            let offer = SkipOffer(title: title, end: end)
            if skipOffer != offer { skipOffer = offer }
            return
        }
        if skipOffer != nil { skipOffer = nil }
    }

    func skipBack() { skip(by: .seconds(-Prefs.int(Prefs.skipBack, default: 10))) }
    func skipForward() { skip(by: .seconds(Prefs.int(Prefs.skipForward, default: 30))) }

    func setRate(_ rate: Double) {
        guard item != nil else { return }
        player.setPlaybackRate(rate)
    }

    func setVolume(_ volume: Double) {
        player.setVolume(volume)
        if Prefs.bool(Prefs.rememberVolume, default: true) {
            UserDefaults.standard.set(volume, forKey: Prefs.volume)
        }
    }

    /// Applies the settings that need the file's tracks, once playback has started.
    /// The player library chooses tracks itself while loading, so the audio and
    /// subtitle preferences are applied through its track API afterwards.
    private func applyTrackPreferences() {
        if !Prefs.bool(Prefs.hardwareDecoding, default: true) { player.setProperty("hwdec", to: "no") }

        func track(in tracks: [MPVMediaTrack], matching code: String) -> MPVMediaTrack? {
            let wanted = Prefs.languageAliases(code)
            guard !wanted.isEmpty else { return nil }
            return tracks.first { wanted.contains(($0.language ?? "").lowercased()) }
        }

        if let audio = track(in: player.audioTracks, matching: Prefs.string(Prefs.audioLanguage)), !audio.isSelected {
            player.selectTrack(audio.id)
        }

        let subtitles = player.subtitleTracks
        switch Prefs.SubtitleMode(rawValue: Prefs.string(Prefs.subtitleMode)) ?? .automatic {
        case .off:
            player.disableTrack(.subtitle)
        case .always:
            let preferred = track(in: subtitles, matching: Prefs.string(Prefs.subtitleLanguage))
            if let choice = preferred ?? subtitles.first(where: \.isSelected) ?? subtitles.first, !choice.isSelected {
                player.selectTrack(choice.id)
            }
        case .automatic:
            // Only forced or default tracks, in the preferred language when there is one.
            let candidates = subtitles.filter { $0.isForced || $0.isDefault }
            let preferred = track(in: candidates, matching: Prefs.string(Prefs.subtitleLanguage))
            if let choice = preferred ?? candidates.first {
                if !choice.isSelected { player.selectTrack(choice.id) }
            } else {
                player.disableTrack(.subtitle)
            }
        }
    }

    /// Applies the Playback settings to the next video.
    private func applyPreferences() {
        player.setProperty("alang", to: Prefs.string(Prefs.audioLanguage))
        player.setProperty("slang", to: Prefs.string(Prefs.subtitleLanguage))
        player.setProperty("hwdec", to: Prefs.bool(Prefs.hardwareDecoding, default: true) ? "auto" : "no")

        if Prefs.bool(Prefs.rememberVolume, default: true),
           let volume = UserDefaults.standard.object(forKey: Prefs.volume) as? Double
        {
            player.setVolume(volume)
        }
    }

    // MARK: Test support

    @ObservationIgnored
    private let debugID = UUID().uuidString.prefix(8)

    /// With the hidden `debugPlayerStatus` default on, writes the player's state to a
    /// file twice a second so automated checks can read it.
    private func writeDebugStatus() {
        guard Prefs.bool("debugPlayerStatus", default: false) else { return }

        func describe(_ track: MPVMediaTrack?) -> String {
            guard let track else { return "none" }
            return [track.language, track.title, track.codec].compactMap(\.self).joined(separator: "/")
        }
        let status: [String: Any] = [
            "item": item?.name ?? "",
            "episode": item?.episodeLabel ?? "",
            "state": String(describing: player.state),
            "position": player.position.seconds,
            "duration": player.duration.seconds,
            "rate": player.playbackRate,
            "volume": player.volume,
            "muted": player.isMuted,
            "paused": player.isPaused,
            "audio": describe(player.audioTracks.first(where: \.isSelected)),
            "audioTracks": player.audioTracks.map { describe($0) },
            "subtitle": describe(player.subtitleTracks.first(where: \.isSelected)),
            "subtitleTracks": player.subtitleTracks.map { describe($0) },
            "queue": queue.count,
            "pip": isInPictureInPicture,
            "local": currentURL?.isFileURL ?? false,
            "lastError": String(describing: player.lastError),
            "segments": segments.map { "\($0.type?.rawValue ?? "?") \(Duration(ticks: $0.startTicks ?? 0).clock)-\(Duration(ticks: $0.endTicks ?? 0).clock)" },
            "skipOffer": skipOffer?.title ?? "",
            "trickplay": trickplay != nil,
            "chapters": chapters.count,
            "chapter": currentChapter?.title ?? "",
            "audioDelay": audioDelay,
            "subtitleDelay": subtitleDelay,

            "diagnostics": String(String(describing: player.playbackDiagnostics).prefix(900)),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: status, options: [.sortedKeys]) else { return }
        let directory = DownloadManager.directory.deletingLastPathComponent()
        try? data.write(to: directory.appending(path: "player-status-\(debugID).json"), options: .atomic)
    }

    // MARK: Staying awake

    @ObservationIgnored
    private var wakeActivity: NSObjectProtocol?

    /// Keeps the display and the Mac awake while a video is actually playing, so
    /// the screen saver and screen lock do not start mid-film. Released on pause
    /// and when the player closes, so a paused video does not hold the Mac awake.
    private func updateWakeLock() {
        let playing = item != nil && !player.isPaused && errorMessage == nil
        if playing, wakeActivity == nil {
            wakeActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled],
                reason: "Playing video"
            )
        } else if !playing, let activity = wakeActivity {
            ProcessInfo.processInfo.endActivity(activity)
            wakeActivity = nil
        }
    }

    // MARK: Monitoring

    private func report() {
        guard let library, let id = item?.id, didStart else { return }
        let position = player.position, paused = player.isPaused, session = sessionID
        Task { await library.reportProgress(itemID: id, sessionID: session, position: position, paused: paused) }
    }

    private func startMonitoring() {
        monitor?.cancel()
        monitor = Task { [weak self] in
            var ticks = 0
            var stalledTicks = 0
            var releasedAudio = false

            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                ticks += 1

                switch player.state {
                case .playing where !didStart:
                    didStart = true
                    applyTrackPreferences()
                    if let library, let id = item?.id {
                        await library.reportStart(itemID: id, sessionID: sessionID, position: player.position)
                    }
                case .ended:
                    if Prefs.bool(Prefs.autoPlayNext, default: true), hasNext {
                        playNext()
                    } else {
                        close()
                    }
                    return
                case let .failed(error):
                    errorMessage = String(describing: error)
                    return
                default:
                    break
                }

                // mpv's AVFoundation audio output keeps a core busy while playback is
                // paused waiting for the network. Reloading the output closes it until
                // playback resumes; mpv opens it again by itself.
                if didStart, player.bufferStatus.isBuffering, player.state != .seeking {
                    stalledTicks += 1
                    if stalledTicks == 3, !releasedAudio {
                        releasedAudio = true
                        player.command("ao-reload")
                    }
                } else {
                    stalledTicks = 0
                    releasedAudio = false
                }

                updateSkipOffer()
                updateWakeLock()
                NowPlaying.update(from: self, library: library)

                // Report progress every ten seconds.
                if ticks % 20 == 0 { report() }
                writeDebugStatus()
            }
        }
    }
}
