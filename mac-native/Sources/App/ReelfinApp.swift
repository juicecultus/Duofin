import JellyfinAPI
import SwiftUI

@main
struct ReelfinApp: App {

    @State
    private var session = AppSession()
    @State
    private var reachability = Reachability()

    var body: some Scene {
        // Each window browses and plays independently.
        WindowGroup("Reelfin", id: "browser") {
            WindowRoot(initialItemID: nil)
                .environment(session)
                .environment(reachability)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1320, height: 860)
        .windowToolbarStyle(.unified)
        .commands {
            LibraryCommands()
            PlaybackCommands()
        }

        // "Open in New Window": a window that starts on one item's page.
        WindowGroup("Reelfin", id: "item", for: String.self) { $itemID in
            WindowRoot(initialItemID: itemID)
                .environment(session)
                .environment(reachability)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1320, height: 860)
        .windowToolbarStyle(.unified)
        .commandsRemoved()

        Settings {
            SettingsView()
                .environment(session)
        }
    }
}

/// One window: its own player, navigation and section state.
struct WindowRoot: View {

    @Environment(AppSession.self)
    private var session

    let initialItemID: String?

    @State
    private var player = PlayerModel()

    @AppStorage(Prefs.appearance)
    private var appearance = Prefs.Appearance.system
    @AppStorage(Prefs.accent)
    private var accent = Prefs.Accent.purple

    var body: some View {
        ZStack {
            if let client = session.client, let user = session.user {
                MainView(initialItemID: initialItemID)
                    .environment(\.library, Library(client: client, userID: user.userID))
                    .id(user.userID)
            } else {
                SignInView()
            }

            if player.item != nil {
                // In picture-in-picture the player stays mounted, because it owns the
                // video surface, but steps aside so the library can be used.
                PlayerView()
                    .opacity(player.isInPictureInPicture ? 0 : 1)
                    .allowsHitTesting(!player.isInPictureInPicture)
                    .accessibilityHidden(player.isInPictureInPicture)
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .animation(.smooth(duration: 0.25), value: player.item?.id)
        .environment(player)
        .focusedSceneValue(\.player, player)

        .tint(accent.color)
        .preferredColorScheme(appearance.colorScheme)
        .onDisappear { player.close() }
        .task { await session.validate() }
    }
}

private struct LibraryKey: EnvironmentKey {
    static let defaultValue: Library? = nil
}

extension EnvironmentValues {
    var library: Library? {
        get { self[LibraryKey.self] }
        set { self[LibraryKey.self] = newValue }
    }
}

private struct PlayerFocusKey: FocusedValueKey {
    typealias Value = PlayerModel
}

extension FocusedValues {
    /// The player of the frontmost window.
    var player: PlayerModel? {
        get { self[PlayerFocusKey.self] }
        set { self[PlayerFocusKey.self] = newValue }
    }
}

struct PlaybackCommands: Commands {

    @FocusedValue(\.player)
    private var player

    /// Single-key shortcuts apply only while the full player has the window, so they
    /// never swallow typing in the library during picture-in-picture.
    private var playerHasWindow: Bool {
        guard let player else { return false }
        return player.item != nil && !player.isInPictureInPicture
    }

    private var isPlaying: Bool { player?.item != nil }

    var body: some Commands {
        CommandMenu("Playback") {
            Button(player?.isPaused ?? true ? "Play" : "Pause") { player?.togglePlayback() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!playerHasWindow)
            Button("Skip Back") { player?.skipBack() }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(!playerHasWindow)
            Button("Skip Forward") { player?.skipForward() }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(!playerHasWindow)
            Button("Next Episode") { player?.playNext() }
                .keyboardShortcut(.rightArrow, modifiers: [.command])
                .disabled(player?.hasNext != true)
            Button("Next Chapter") { player?.nextChapter() }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
                .disabled(player?.chapters.isEmpty ?? true)
            Button("Previous Chapter") { player?.previousChapter() }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
                .disabled(player?.chapters.isEmpty ?? true)
            Button("Skip Intro or Credits") { player?.skipSegment() }
                .disabled(player?.skipOffer == nil)
            Divider()
            Menu("Audio Sync") {
                Button("Audio Later by 0.1 s") { player.map { $0.setAudioDelay($0.audioDelay + 0.1) } }
                Button("Audio Earlier by 0.1 s") { player.map { $0.setAudioDelay($0.audioDelay - 0.1) } }
                Button("Reset Audio Sync") { player?.setAudioDelay(0) }
            }
            .disabled(!isPlaying)
            Menu("Subtitle Sync") {
                Button("Subtitles Later by 0.1 s") { player.map { $0.setSubtitleDelay($0.subtitleDelay + 0.1) } }
                Button("Subtitles Earlier by 0.1 s") { player.map { $0.setSubtitleDelay($0.subtitleDelay - 0.1) } }
                Button("Reset Subtitle Sync") { player?.setSubtitleDelay(0) }
            }
            .disabled(!isPlaying)
            Divider()
            Button(player?.isMuted ?? false ? "Unmute" : "Mute") { player?.toggleMute() }
                .keyboardShortcut("m", modifiers: [])
                .disabled(!playerHasWindow)
            Menu("Speed") {
                ForEach(Prefs.speeds, id: \.self) { speed in
                    Button(Prefs.speedLabel(speed)) { player?.setRate(speed) }
                }
            }
            .disabled(!isPlaying)
            Divider()
            Button(player?.isInPictureInPicture ?? false ? "Exit Picture in Picture" : "Picture in Picture") {
                player?.togglePictureInPicture()
            }
            .keyboardShortcut("p", modifiers: [.control, .command])
            .disabled(!isPlaying || player?.supportsPictureInPicture != true)
            Button("Toggle Full Screen") { NSApp.keyWindow?.toggleFullScreen(nil) }
                .keyboardShortcut("f", modifiers: [])
                .disabled(!playerHasWindow)
            Divider()
            Button("Close Player") { player?.close() }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(!playerHasWindow)
        }
    }
}
