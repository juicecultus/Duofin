import AppKit
import JellyfinAPI
import MediaPlayer

/// Publishes the playing video to macOS (Control Center, media keys, AirPods)
/// and routes those controls to the most recently started player.
@MainActor
enum NowPlaying {

    private static weak var active: PlayerModel?
    private static var registered = false
    private static var artworkItemID: String?

    static func activate(_ model: PlayerModel) {
        active = model
        register()
    }

    static func deactivate(_ model: PlayerModel) {
        guard active === model else { return }
        active = nil
        artworkItemID = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    /// Refreshes title, position and rate. Called a couple of times a second.
    static func update(from model: PlayerModel, library: Library?) {
        guard active === model, let item = model.item else { return }

        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = item.name ?? ""
        info[MPMediaItemPropertyArtist] = item.seriesName ?? item.productionYear.map(String.init) ?? ""
        info[MPMediaItemPropertyAlbumTitle] = item.episodeLabel ?? ""
        info[MPMediaItemPropertyPlaybackDuration] = model.player.duration.seconds
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = model.player.position.seconds
        info[MPNowPlayingInfoPropertyPlaybackRate] = model.isPaused ? 0 : model.player.playbackRate
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.video.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = model.isPaused ? .paused : .playing

        if artworkItemID != item.id, let url = library?.posterURL(for: item, width: 600) {
            artworkItemID = item.id
            let id = item.id
            Task {
                guard let (data, _) = try? await URLSession.shared.data(from: url), let image = NSImage(data: data),
                      artworkItemID == id else { return }
                var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            }
        }
    }

    private static func register() {
        guard !registered else { return }
        registered = true
        let center = MPRemoteCommandCenter.shared()

        func handle(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlayerModel, MPRemoteCommandEvent) -> Void) {
            command.isEnabled = true
            command.addTarget { event in
                MainActor.assumeIsolated {
                    guard let model = active, model.item != nil else { return .noActionableNowPlayingItem }
                    action(model, event)
                    return .success
                }
            }
        }

        handle(center.playCommand) { model, _ in if model.isPaused { model.togglePlayback() } }
        handle(center.pauseCommand) { model, _ in if !model.isPaused { model.togglePlayback() } }
        handle(center.togglePlayPauseCommand) { model, _ in model.togglePlayback() }
        handle(center.nextTrackCommand) { model, _ in model.playNext() }
        handle(center.skipForwardCommand) { model, _ in model.skipForward() }
        handle(center.skipBackwardCommand) { model, _ in model.skipBack() }
        handle(center.changePlaybackPositionCommand) { model, event in
            if let event = event as? MPChangePlaybackPositionCommandEvent {
                model.seek(to: .seconds(event.positionTime))
            }
        }
    }
}
