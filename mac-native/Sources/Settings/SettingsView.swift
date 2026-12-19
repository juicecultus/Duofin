import SwiftUI

struct SettingsView: View {

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Playback", systemImage: "play.circle") { PlaybackSettings() }
            Tab("Downloads", systemImage: "arrow.down.circle") { DownloadSettings() }
            Tab("Account", systemImage: "person.crop.circle") { AccountSettings() }
        }
        .scenePadding()
        .frame(width: 520)
    }
}

// MARK: General

private struct GeneralSettings: View {

    @AppStorage(Prefs.appearance)
    private var appearance = Prefs.Appearance.system
    @AppStorage(Prefs.accent)
    private var accent = Prefs.Accent.purple
    @AppStorage(Prefs.posterSize)
    private var posterSize = Prefs.PosterSize.medium
    @AppStorage(Prefs.showProgress)
    private var showProgress = true
    @AppStorage(Prefs.showBadges)
    private var showBadges = true
    @AppStorage(Prefs.homeContinue)
    private var homeContinue = true
    @AppStorage(Prefs.homeNextUp)
    private var homeNextUp = true
    @AppStorage(Prefs.homeLatest)
    private var homeLatest = true
    @AppStorage(Prefs.defaultSort)
    private var defaultSort = LibraryView.Sort.name

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $appearance) {
                    ForEach(Prefs.Appearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)

                Picker("Accent color", selection: $accent) {
                    ForEach(Prefs.Accent.allCases) { option in
                        Label {
                            Text(option.title)
                        } icon: {
                            Image(systemName: "circle.fill").foregroundStyle(option.color)
                        }
                        .tag(option)
                    }
                }
            }

            Section("Posters") {
                Picker("Poster size", selection: $posterSize) {
                    ForEach(Prefs.PosterSize.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Show progress bars", isOn: $showProgress)
                Toggle("Show watched and unwatched badges", isOn: $showBadges)
            }

            Section("Home") {
                Toggle("Continue Watching", isOn: $homeContinue)
                Toggle("Next Up", isOn: $homeNextUp)
                Toggle("Latest in each library", isOn: $homeLatest)
            }

            Section("Libraries") {
                Picker("Default sort", selection: $defaultSort) {
                    ForEach(LibraryView.Sort.allCases) { Text($0.rawValue).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Playback

private struct PlaybackSettings: View {

    @AppStorage(Prefs.skipBack)
    private var skipBack = 10
    @AppStorage(Prefs.skipForward)
    private var skipForward = 30
    @AppStorage(Prefs.autoPlayNext)
    private var autoPlayNext = true
    @AppStorage(Prefs.resumeRewind)
    private var resumeRewind = 0
    @AppStorage(Prefs.segmentMode)
    private var segmentMode = Prefs.SegmentMode.ask
    @AppStorage(Prefs.defaultSpeed)
    private var defaultSpeed = 1.0
    @AppStorage(Prefs.audioLanguage)
    private var audioLanguage = ""
    @AppStorage(Prefs.subtitleLanguage)
    private var subtitleLanguage = ""
    @AppStorage(Prefs.subtitleMode)
    private var subtitleMode = Prefs.SubtitleMode.automatic
    @AppStorage(Prefs.rememberVolume)
    private var rememberVolume = true
    @AppStorage(Prefs.hardwareDecoding)
    private var hardwareDecoding = true

    var body: some View {
        Form {
            Section("Controls") {
                Picker("Skip back", selection: $skipBack) {
                    ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) seconds").tag($0) }
                }
                Picker("Skip forward", selection: $skipForward) {
                    ForEach([10, 15, 30, 60], id: \.self) { Text("\($0) seconds").tag($0) }
                }
                Picker("Default speed", selection: $defaultSpeed) {
                    ForEach(Prefs.speeds, id: \.self) { Text(Prefs.speedLabel($0)).tag($0) }
                }
                Toggle("Remember volume", isOn: $rememberVolume)
            }

            Section("Resuming") {
                Picker("Rewind when resuming", selection: $resumeRewind) {
                    Text("Off").tag(0)
                    ForEach([5, 10, 30], id: \.self) { Text("\($0) seconds").tag($0) }
                }
                Toggle("Play next episode automatically", isOn: $autoPlayNext)
                Picker("Intros, recaps and credits", selection: $segmentMode) {
                    ForEach(Prefs.SegmentMode.allCases) { Text($0.title).tag($0) }
                }
            }

            Section("Audio and Subtitles") {
                Picker("Preferred audio language", selection: $audioLanguage) {
                    ForEach(Prefs.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
                Picker("Subtitles", selection: $subtitleMode) {
                    ForEach(Prefs.SubtitleMode.allCases) { Text($0.title).tag($0) }
                }
                Picker("Preferred subtitle language", selection: $subtitleLanguage) {
                    ForEach(Prefs.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
                .disabled(subtitleMode == .off)
            }

            Section {
                Toggle("Hardware video decoding", isOn: $hardwareDecoding)
            } header: {
                Text("Video")
            } footer: {
                Text("Reelfin plays the original file without transcoding. Turn hardware decoding off only if a video shows artifacts. Changes apply to the next video you start.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Downloads

private struct DownloadSettings: View {

    @AppStorage(Prefs.simultaneousDownloads)
    private var simultaneous = 2
    @AppStorage(Prefs.downloadWatchedCleanup)
    private var removeWhenWatched = false

    @State
    private var confirmingRemoveAll = false

    private var downloads: DownloadManager { .shared }

    var body: some View {
        Form {
            Section("Downloading") {
                Picker("Download at once", selection: $simultaneous) {
                    ForEach(1 ... 4, id: \.self) { Text("\($0)").tag($0) }
                }
                .onChange(of: simultaneous) { downloads.settingsChanged() }
                Toggle("Remove a download after it has been watched", isOn: $removeWhenWatched)
            }

            Section("Storage") {
                LabeledContent("Saved videos", value: "\(downloads.records.filter { $0.status == .done }.count)")
                LabeledContent("Space used", value: ByteCountFormatter.string(fromByteCount: downloads.totalBytes, countStyle: .file))
                LabeledContent("Location") {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([DownloadManager.directory])
                    }
                }
                Button("Remove All Downloads…", role: .destructive) { confirmingRemoveAll = true }
                    .disabled(downloads.records.isEmpty)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Remove all downloads?", isPresented: $confirmingRemoveAll) {
            Button("Remove All", role: .destructive) { downloads.removeAll(downloads.records.map(\.id)) }
        } message: {
            Text("The saved files are deleted from this Mac. Your library on the server is not changed.")
        }
    }
}

// MARK: Account

private struct AccountSettings: View {

    @Environment(AppSession.self)
    private var session

    var body: some View {
        Form {
            Section("Account") {
                if let user = session.user {
                    LabeledContent("User", value: user.userName)
                    LabeledContent("Server", value: user.serverName ?? "Jellyfin")
                    LabeledContent("Address", value: user.serverURL.absoluteString)
                    LabeledContent("Login stored in", value: TokenStore.storageDescription)
                    Button("Sign Out", role: .destructive) { session.signOut() }
                } else {
                    Text("Not signed in").foregroundStyle(.secondary)
                }
            }

            Section("About") {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                LabeledContent("Player", value: "mpv")
                Link("Jellyfin", destination: URL(string: "https://jellyfin.org")!)
            }
        }
        .formStyle(.grouped)
    }
}
