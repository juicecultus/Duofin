import JellyfinAPI
import MPVUI
import SwiftUI

/// Full-window video with Liquid Glass controls that fade out while watching.
struct PlayerView: View {

    @Environment(PlayerModel.self)
    private var model

    @AppStorage(Prefs.skipBack)
    private var skipBack = 10
    @AppStorage(Prefs.skipForward)
    private var skipForward = 30

    @State
    private var showsControls = true
    @State
    private var hideTask: Task<Void, Never>?
    @State
    private var scrubPosition: Double?
    @State
    private var isOverControls = false
    /// Pointer position over the scrubber, as a fraction of its width.
    @State
    private var hoverFraction: Double?
    @State
    private var scrubberWidth: CGFloat = 1

    private var player: MPVPlayer { model.player }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            MPVVideoPlayer(player: player)
                .ignoresSafeArea()

            if model.isBuffering, model.errorMessage == nil {
                ProgressView()
                    .controlSize(.large)
                    .padding(22)
                    .glassEffect(.regular, in: .circle)
            }

            if let message = model.errorMessage {
                ContentUnavailableView {
                    Label("Playback Failed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Close") { model.close() }.buttonStyle(.glassProminent)
                }
            }

            controls
                .opacity(showsControls ? 1 : 0)
                .allowsHitTesting(showsControls)

            if let offer = model.skipOffer {
                Button(offer.title, systemImage: "forward.fill") { model.skipSegment() }
                    .buttonStyle(.glassProminent)
                    .controlSize(.extraLarge)
                    .keyboardShortcut("s", modifiers: [])
                    .padding(.trailing, 28)
                    .padding(.bottom, showsControls ? 150 : 40)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
        .contentShape(.rect)
        .onTapGesture(count: 2) { NSApp.keyWindow?.toggleFullScreen(nil) }
        .onTapGesture { model.togglePlayback() }
        .onContinuousHover { phase in
            if case .active = phase { revealControls() }
        }
        .onAppear(perform: revealControls)
        .onDisappear {
            hideTask?.cancel()
            NSCursor.setHiddenUntilMouseMoves(false)
        }
        .onChange(of: model.isPaused) { _, _ in revealControls() }
        .animation(.smooth(duration: 0.25), value: showsControls)
        .animation(.smooth(duration: 0.25), value: model.skipOffer)
        .toolbar(model.isInPictureInPicture ? .automatic : .hidden, for: .windowToolbar)
        // The player is always dark, whatever the window's theme.
        .environment(\.colorScheme, .dark)
    }

    // MARK: Controls

    private var controls: some View {
        VStack {
            topBar
            Spacer()
            bottomBar
        }
        .padding(20)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button("Close", systemImage: "xmark") { model.close() }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.extraLarge)

            VStack(alignment: .leading, spacing: 1) {
                Text(model.item?.cardTitle ?? "").font(.headline)
                if let subtitle = model.item?.cardSubtitle {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .shadow(color: .black.opacity(0.6), radius: 4)

            Spacer()
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            scrubber

            HStack(spacing: 14) {
                Text(currentPosition.clock)
                    .monospacedDigit()
                    .frame(minWidth: 64, alignment: .leading)

                Spacer()

                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button("Skip Back", systemImage: "gobackward.\(skipBack)") {
                            model.skip(by: .seconds(-skipBack))
                        }
                        Button(model.isPaused ? "Play" : "Pause", systemImage: model.isPaused ? "play.fill" : "pause.fill") {
                            model.togglePlayback()
                        }
                        .font(.title2)
                        Button("Skip Forward", systemImage: "goforward.\(skipForward)") {
                            model.skip(by: .seconds(skipForward))
                        }
                        if model.hasNext {
                            Button("Next Episode", systemImage: "forward.end.fill") { model.playNext() }
                        }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.extraLarge)
                }

                Spacer()

                HStack(spacing: 8) {
                    trackMenu("Audio", systemImage: "waveform", tracks: player.audioTracks, type: .audio, allowsOff: false)
                    trackMenu("Subtitles", systemImage: "captions.bubble", tracks: player.subtitleTracks, type: .subtitle, allowsOff: true)

                    Button(model.isMuted ? "Unmute" : "Mute", systemImage: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill") {
                        model.toggleMute()
                    }
                    Slider(value: Binding(get: { player.volume }, set: { model.setVolume($0) }), in: 0 ... 100)
                        .frame(width: 80)
                        .controlSize(.small)

                    if !model.chapters.isEmpty {
                        Menu("Chapters", systemImage: "list.bullet.rectangle") {
                            ForEach(model.chapters, id: \.id) { chapter in
                                Toggle(
                                    "\(chapter.title ?? "Chapter \(chapter.id + 1)")  ·  \(chapter.startTime.clock)",
                                    isOn: Binding(
                                        get: { model.currentChapter?.id == chapter.id },
                                        set: { if $0 { model.seek(to: chapter) } }
                                    )
                                )
                            }
                        }
                        .menuIndicator(.hidden)
                    }

                    Menu("Sync", systemImage: "timer") {
                        Section("Audio delay: \(delayLabel(model.audioDelay))") {
                            Button("Later by 0.1 s") { model.setAudioDelay(model.audioDelay + 0.1) }
                            Button("Earlier by 0.1 s") { model.setAudioDelay(model.audioDelay - 0.1) }
                            Button("Reset") { model.setAudioDelay(0) }.disabled(model.audioDelay == 0)
                        }
                        Section("Subtitle delay: \(delayLabel(model.subtitleDelay))") {
                            Button("Later by 0.1 s") { model.setSubtitleDelay(model.subtitleDelay + 0.1) }
                            Button("Earlier by 0.1 s") { model.setSubtitleDelay(model.subtitleDelay - 0.1) }
                            Button("Reset") { model.setSubtitleDelay(0) }.disabled(model.subtitleDelay == 0)
                        }
                    }
                    .menuIndicator(.hidden)

                    Menu("Speed", systemImage: "gauge.with.dots.needle.67percent") {
                        ForEach(Prefs.speeds, id: \.self) { speed in
                            Toggle(Prefs.speedLabel(speed), isOn: Binding(
                                get: { abs(player.playbackRate - speed) < 0.01 },
                                set: { if $0 { model.setRate(speed) } }
                            ))
                        }
                    }
                    .menuIndicator(.hidden)

                    Button("Picture in Picture", systemImage: "pip.enter") {
                        model.togglePictureInPicture()
                    }
                    .disabled(!model.supportsPictureInPicture)

                    Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") {
                        NSApp.keyWindow?.toggleFullScreen(nil)
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .frame(minWidth: 64, alignment: .trailing)

                Text("-" + (player.duration - currentPosition).clock)
                    .monospacedDigit()
                    .frame(minWidth: 64, alignment: .trailing)
            }
            .font(.callout)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: 980)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        .onHover { isOverControls = $0 }
    }

    private var currentPosition: Duration {
        scrubPosition.map { .seconds($0) } ?? player.position
    }

    private var scrubber: some View {
        Slider(
            value: Binding(
                get: { scrubPosition ?? player.position.seconds },
                set: { scrubPosition = $0 }
            ),
            in: 0 ... max(player.duration.seconds, 1)
        ) { editing in
            if !editing, let target = scrubPosition {
                model.seek(to: .seconds(target))
                // Hold the thumb until the player catches up.
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    scrubPosition = nil
                }
            }
        }
        .controlSize(.small)
        .disabled(!player.isSeekable)
        .accessibilityLabel("Position")
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { scrubberWidth = max(1, $0) }
        .onContinuousHover { phase in
            switch phase {
            case let .active(point): hoverFraction = min(1, max(0, point.x / scrubberWidth))
            case .ended: hoverFraction = nil
            }
        }
        .overlay(alignment: .topLeading) {
            if let fraction = previewFraction, player.duration > .zero {
                let time = Duration.seconds(player.duration.seconds * fraction)
                ScrubPreview(trickplay: model.trickplay, time: time, chapter: chapterTitle(at: time))
                    .fixedSize()
                    .alignmentGuide(.leading) { $0.width / 2 }
                    .alignmentGuide(.top) { $0.height + 14 }
                    .offset(x: min(scrubberWidth - 110, max(110, scrubberWidth * fraction)))
            }
        }
    }

    /// Where the preview points: the drag position, else the hover position.
    private var previewFraction: Double? {
        if let scrubPosition, player.duration > .zero { return scrubPosition / player.duration.seconds }
        return hoverFraction
    }

    private func chapterTitle(at time: Duration) -> String? {
        model.chapters.last(where: { $0.startTime <= time })?.title
    }

    private func trackMenu(_ title: String, systemImage: String, tracks: [MPVMediaTrack], type: MPVTrackType, allowsOff: Bool) -> some View {
        Menu(title, systemImage: systemImage) {
            if allowsOff {
                Toggle("Off", isOn: Binding(
                    get: { !tracks.contains(where: \.isSelected) },
                    set: { if $0 { player.disableTrack(type) } }
                ))
            }
            ForEach(tracks, id: \.id) { track in
                Toggle(label(for: track), isOn: Binding(
                    get: { track.isSelected },
                    set: { if $0 { player.selectTrack(track.id) } }
                ))
            }
        }
        .menuIndicator(.hidden)
        .disabled(tracks.isEmpty)
    }

    private func delayLabel(_ seconds: Double) -> String {
        seconds == 0 ? "none" : String(format: "%+.1f s", seconds)
    }

    private func label(for track: MPVMediaTrack) -> String {
        let language = track.language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
        let parts = [track.title, language, track.codec?.uppercased()].compactMap(\.self).filter { !$0.isEmpty }
        return parts.isEmpty ? "Track \(track.mpvID)" : parts.joined(separator: " · ")
    }

    // MARK: Visibility

    private func revealControls() {
        showsControls = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, !model.isPaused, !isOverControls, scrubPosition == nil else { return }
            showsControls = false
            // Leave the pointer alone while the library is in use behind a floating video.
            if !model.isInPictureInPicture { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }
}
