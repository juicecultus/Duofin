import JellyfinAPI
import SwiftUI

/// Keys and value types for the app's settings, stored in UserDefaults.
enum Prefs {

    // General
    static let appearance = "appearance"
    static let accent = "accentColor"
    static let posterSize = "posterSize"
    static let showProgress = "showProgressBars"
    static let showBadges = "showPlayedBadges"
    static let homeContinue = "homeShowContinueWatching"
    static let homeNextUp = "homeShowNextUp"
    static let homeLatest = "homeShowLatest"
    static let defaultSort = "libraryDefaultSort"

    // Playback
    static let skipBack = "skipBackSeconds"
    static let skipForward = "skipForwardSeconds"
    static let autoPlayNext = "autoPlayNextEpisode"
    static let defaultSpeed = "defaultPlaybackSpeed"
    static let audioLanguage = "preferredAudioLanguage"
    static let subtitleLanguage = "preferredSubtitleLanguage"
    static let subtitleMode = "subtitleMode"
    static let rememberVolume = "rememberVolume"
    static let volume = "lastVolume"
    static let hardwareDecoding = "hardwareDecoding"
    static let resumeRewind = "resumeRewindSeconds"
    static let segmentMode = "mediaSegmentMode"

    /// What to do when playback reaches an intro, recap, preview or credits.
    enum SegmentMode: String, CaseIterable, Identifiable {
        case ask, skip, off

        var id: String { rawValue }

        var title: String {
            switch self {
            case .ask: "Show a Skip button"
            case .skip: "Skip automatically"
            case .off: "Do nothing"
            }
        }
    }

    // Downloads
    static let simultaneousDownloads = "simultaneousDownloads"
    static let downloadWatchedCleanup = "removeDownloadWhenWatched"

    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark

        var id: String { rawValue }
        var title: String { rawValue.capitalized }

        var colorScheme: ColorScheme? {
            switch self {
            case .system: nil
            case .light: .light
            case .dark: .dark
            }
        }
    }

    enum Accent: String, CaseIterable, Identifiable {
        case purple, blue, teal, green, orange, pink, red

        var id: String { rawValue }
        var title: String { rawValue.capitalized }

        var color: Color {
            switch self {
            case .purple: .purple
            case .blue: .blue
            case .teal: .teal
            case .green: .green
            case .orange: .orange
            case .pink: .pink
            case .red: .red
            }
        }
    }

    enum PosterSize: String, CaseIterable, Identifiable {
        case small, medium, large

        var id: String { rawValue }
        var title: String { rawValue.capitalized }

        /// Minimum grid column width.
        var gridMinimum: CGFloat {
            switch self {
            case .small: 120
            case .medium: 150
            case .large: 190
            }
        }

        var shelfPoster: CGFloat { gridMinimum }
        var shelfLandscape: CGFloat { gridMinimum * 1.8 }

        var columns: [GridItem] {
            [GridItem(.adaptive(minimum: gridMinimum, maximum: gridMinimum + 40), spacing: 18, alignment: .top)]
        }
    }

    enum SubtitleMode: String, CaseIterable, Identifiable {
        case automatic, always, off

        var id: String { rawValue }

        var title: String {
            switch self {
            case .automatic: "Forced and default only"
            case .always: "Always on"
            case .off: "Off"
            }
        }
    }

    /// Languages offered for audio and subtitle preferences, as ISO 639-2 codes for mpv.
    static let languages: [(code: String, name: String)] = [
        ("", "No preference"), ("eng", "English"), ("spa", "Spanish"), ("fre", "French"), ("ger", "German"),
        ("ita", "Italian"), ("por", "Portuguese"), ("dut", "Dutch"), ("swe", "Swedish"), ("nor", "Norwegian"),
        ("dan", "Danish"), ("fin", "Finnish"), ("pol", "Polish"), ("rum", "Romanian"), ("rus", "Russian"),
        ("ukr", "Ukrainian"), ("tur", "Turkish"), ("ara", "Arabic"), ("heb", "Hebrew"), ("hin", "Hindi"),
        ("jpn", "Japanese"), ("kor", "Korean"), ("chi", "Chinese"),
    ]

    /// The codes a file may use for one of `languages`: ISO 639-1 and both 639-2 forms.
    static func languageAliases(_ code: String) -> Set<String> {
        let table: [String: [String]] = [
            "eng": ["en"], "spa": ["es"], "fre": ["fr", "fra"], "ger": ["de", "deu"], "ita": ["it"], "por": ["pt"],
            "dut": ["nl", "nld"], "swe": ["sv"], "nor": ["no", "nb", "nob"], "dan": ["da"], "fin": ["fi"], "pol": ["pl"],
            "rum": ["ro", "ron"], "rus": ["ru"], "ukr": ["uk"], "tur": ["tr"], "ara": ["ar"], "heb": ["he"],
            "hin": ["hi"], "jpn": ["ja"], "kor": ["ko"], "chi": ["zh", "zho"],
        ]
        guard !code.isEmpty else { return [] }
        return Set([code] + (table[code] ?? []))
    }

    static func segmentTitle(_ type: JellyfinAPI.MediaSegmentType) -> String? {
        switch type {
        case .intro: "Skip Intro"
        case .outro: "Skip Credits"
        case .recap: "Skip Recap"
        case .preview: "Skip Preview"
        case .commercial: "Skip Ad"
        default: nil
        }
    }

    static let speeds: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]

    static func speedLabel(_ speed: Double) -> String {
        speed == 1 ? "Normal" : "\(speed.formatted(.number.precision(.fractionLength(0 ... 2))))×"
    }

    // MARK: Reads outside SwiftUI

    static func bool(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? value
    }

    static func int(_ key: String, default value: Int) -> Int {
        UserDefaults.standard.object(forKey: key) as? Int ?? value
    }

    static func double(_ key: String, default value: Double) -> Double {
        UserDefaults.standard.object(forKey: key) as? Double ?? value
    }

    static func string(_ key: String) -> String {
        UserDefaults.standard.string(forKey: key) ?? ""
    }
}
