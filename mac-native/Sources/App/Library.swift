import Foundation
import JellyfinAPI
import Observation

/// Typed access to the parts of the Jellyfin API the app uses.
struct Library {

    let client: JellyfinClient
    let userID: String

    private static let cardFields: [ItemFields] = [.primaryImageAspectRatio, .overview, .genres, .width, .height, .tags]

    // MARK: Home

    func resume() async throws -> [BaseItemDto] {
        let parameters = Paths.GetResumeItemsParameters(
            userID: userID, limit: 20, fields: Self.cardFields, mediaTypes: [.video], enableUserData: true
        )
        return try await client.send(Paths.getResumeItems(parameters: parameters)).value.items ?? []
    }

    func nextUp() async throws -> [BaseItemDto] {
        let parameters = Paths.GetNextUpParameters(userID: userID, limit: 20, fields: Self.cardFields, enableUserData: true)
        return try await client.send(Paths.getNextUp(parameters: parameters)).value.items ?? []
    }

    func nextUp(seriesID: String) async throws -> BaseItemDto? {
        let parameters = Paths.GetNextUpParameters(userID: userID, limit: 1, fields: Self.cardFields, seriesID: seriesID, enableUserData: true)
        return try await client.send(Paths.getNextUp(parameters: parameters)).value.items?.first
    }

    func latest(in parentID: String? = nil) async throws -> [BaseItemDto] {
        let parameters = Paths.GetLatestMediaParameters(
            userID: userID, parentID: parentID, fields: Self.cardFields, enableUserData: true, limit: 20
        )
        return try await client.send(Paths.getLatestMedia(parameters: parameters)).value
    }

    func views() async throws -> [BaseItemDto] {
        try await client.send(Paths.getUserViews(parameters: .init(userID: userID))).value.items ?? []
    }

    // MARK: Browsing

    struct Page {
        var items: [BaseItemDto]
        var total: Int
    }

    func items(
        parentID: String?,
        types: [BaseItemKind]? = nil,
        sortBy: ItemSortBy = .sortName,
        descending: Bool = false,
        favoritesOnly: Bool = false,
        unplayedOnly: Bool = false,
        playedOnly: Bool = false,
        genres: [String] = [],
        years: [Int] = [],
        ratings: [String] = [],
        tags: [String] = [],
        startsWith: String? = nil,
        only4K: Bool = false,
        recursive: Bool = true,
        excluding excludedTypes: [BaseItemKind]? = nil,
        searchTerm: String? = nil,
        start: Int = 0,
        limit: Int = 100
    ) async throws -> Page {
        var filters: [ItemFilter] = []
        if favoritesOnly { filters.append(.isFavorite) }

        let parameters = Paths.GetItemsParameters(
            userID: userID,
            isIs4K: only4K ? true : nil,
            startIndex: start,
            limit: limit,
            isRecursive: recursive,
            searchTerm: searchTerm,
            sortOrder: [descending ? .descending : .ascending],
            parentID: parentID,
            fields: Self.cardFields,
            excludeItemTypes: excludedTypes,
            includeItemTypes: types,
            filters: filters.isEmpty ? nil : filters,
            sortBy: [sortBy],
            isPlayed: playedOnly ? true : (unplayedOnly ? false : nil),
            genres: genres.isEmpty ? nil : genres,
            officialRatings: ratings.isEmpty ? nil : ratings,
            tags: tags.isEmpty ? nil : tags,
            years: years.isEmpty ? nil : years,
            enableUserData: true,
            isCollapseBoxSetItems: excludedTypes == nil ? nil : true,
            nameStartsWith: startsWith,
            enableTotalRecordCount: true
        )
        let result = try await client.send(Paths.getItems(parameters: parameters)).value
        return Page(items: result.items ?? [], total: result.totalRecordCount ?? result.items?.count ?? 0)
    }

    /// What a collection shows: other collections that share its movies as single
    /// tiles, then the movies and series that belong to no other collection.
    ///
    /// The server can group a collection's movies, but it then lists the collection
    /// inside itself and hides its ungrouped movies there, so the grouping is
    /// assembled here from three plain queries.
    func collectionContents(of collectionID: String) async throws -> Page {
        async let direct = items(parentID: collectionID, recursive: false, limit: 1000)
        async let grouped = items(parentID: collectionID, excluding: [.season, .episode], limit: 1000)

        let children = try await direct.items
        let nested = try await grouped.items.filter { $0.type == .boxSet && $0.id != collectionID }

        // Which direct children already sit inside one of the nested collections.
        let members = try await withThrowingTaskGroup(of: [String].self) { group in
            for collection in nested {
                guard let id = collection.id else { continue }
                group.addTask {
                    try await items(parentID: id, recursive: false, limit: 1000).items.compactMap(\.id)
                }
            }
            var all = Set<String>()
            for try await ids in group { all.formUnion(ids) }
            return all
        }

        let loose = children.filter { item in
            item.type != .boxSet && !(item.id.map(members.contains) ?? false)
        }
        let nestedDirect = children.filter { $0.type == .boxSet }
        let combined = (nested + nestedDirect.filter { direct in !nested.contains { $0.id == direct.id } } + loose)
            .sorted { ($0.sortName ?? $0.name ?? "").localizedStandardCompare($1.sortName ?? $1.name ?? "") == .orderedAscending }
        return Page(items: combined, total: combined.count)
    }

    struct Totals: Equatable {
        var total: Int
        var played: Int
        var unplayed: Int { max(0, total - played) }
    }

    /// Counts individual items of the given types under a parent.
    ///
    /// The server groups movies into collections when browsing but not when
    /// filtering by watched state, so the browsing total and the played and
    /// unplayed totals disagree. Counting with collections expanded makes them add up.
    func totals(parentID: String?, types: [BaseItemKind]) async throws -> Totals {
        func count(played: Bool?) async throws -> Int {
            let parameters = Paths.GetItemsParameters(
                userID: userID, limit: 0, isRecursive: true, parentID: parentID, includeItemTypes: types,
                isPlayed: played, isCollapseBoxSetItems: false, enableTotalRecordCount: true
            )
            return try await client.send(Paths.getItems(parameters: parameters)).value.totalRecordCount ?? 0
        }
        async let total = count(played: nil)
        async let played = count(played: true)
        return try await Totals(total: total, played: played)
    }

    /// The genres, years, ratings and tags that exist under a parent.
    func filters(parentID: String?, types: [BaseItemKind]?) async throws -> QueryFiltersLegacy {
        try await client.send(Paths.getQueryFiltersLegacy(parameters: .init(
            userID: userID, parentID: parentID, includeItemTypes: types
        ))).value
    }

    /// Intro, credits, recap and preview ranges for a video.
    func segments(of itemID: String) async -> [MediaSegmentDto] {
        (try? await client.send(Paths.getItemSegments(itemID: itemID)).value.items) ?? []
    }

    func localTrailers(of itemID: String) async -> [BaseItemDto] {
        (try? await client.send(Paths.getLocalTrailers(itemID: itemID, userID: userID)).value) ?? []
    }

    func item(_ id: String) async throws -> BaseItemDto {
        try await client.send(Paths.getItem(itemID: id, userID: userID)).value
    }

    func seasons(of seriesID: String) async throws -> [BaseItemDto] {
        try await client.send(Paths.getSeasons(seriesID: seriesID, parameters: .init(userID: userID, enableUserData: true)))
            .value.items ?? []
    }

    func episodes(of seriesID: String, seasonID: String?) async throws -> [BaseItemDto] {
        let parameters = Paths.GetEpisodesParameters(
            userID: userID, fields: [.overview], seasonID: seasonID, enableUserData: true
        )
        return try await client.send(Paths.getEpisodes(seriesID: seriesID, parameters: parameters)).value.items ?? []
    }

    func similar(to id: String) async throws -> [BaseItemDto] {
        try await client.send(Paths.getSimilarItems(itemID: id, parameters: .init(userID: userID, limit: 16)))
            .value.items ?? []
    }

    // MARK: User data

    func setPlayed(_ played: Bool, itemID: String) async throws {
        if played {
            _ = try await client.send(Paths.markPlayedItem(itemID: itemID, userID: userID))
        } else {
            _ = try await client.send(Paths.markUnplayedItem(itemID: itemID, userID: userID))
        }
    }

    func setFavorite(_ favorite: Bool, itemID: String) async throws {
        if favorite {
            _ = try await client.send(Paths.markFavoriteItem(itemID: itemID, userID: userID))
        } else {
            _ = try await client.send(Paths.unmarkFavoriteItem(itemID: itemID, userID: userID))
        }
    }

    // MARK: Images

    enum ImageKind: String {
        case primary = "Primary"
        case backdrop = "Backdrop"
        case thumb = "Thumb"
        case logo = "Logo"
    }

    func imageURL(itemID: String, kind: ImageKind, tag: String?, maxWidth: Int) -> URL? {
        var components = URLComponents(
            url: client.configuration.url.appending(path: "Items/\(itemID)/Images/\(kind.rawValue)"),
            resolvingAgainstBaseURL: false
        )
        var query = [
            URLQueryItem(name: "maxWidth", value: String(maxWidth)),
            URLQueryItem(name: "quality", value: "90"),
        ]
        if let tag { query.append(URLQueryItem(name: "tag", value: tag)) }
        components?.queryItems = query
        return components?.url
    }

    /// Portrait artwork: the series poster for episodes, otherwise the item's own.
    func posterURL(for item: BaseItemDto, width: Int = 400) -> URL? {
        if item.type == .episode || item.type == .season, let seriesID = item.seriesID {
            return imageURL(itemID: seriesID, kind: .primary, tag: item.seriesPrimaryImageTag, maxWidth: width)
        }
        guard let id = item.id else { return nil }
        return imageURL(itemID: id, kind: .primary, tag: item.imageTags?["Primary"], maxWidth: width)
    }

    /// Wide artwork: the episode still, a thumb, or a backdrop from the item or its parent.
    func landscapeURL(for item: BaseItemDto, width: Int = 640) -> URL? {
        guard let id = item.id else { return nil }

        if item.type == .episode, let tag = item.imageTags?["Primary"] {
            return imageURL(itemID: id, kind: .primary, tag: tag, maxWidth: width)
        }
        if let tag = item.imageTags?["Thumb"] {
            return imageURL(itemID: id, kind: .thumb, tag: tag, maxWidth: width)
        }
        if let tag = item.backdropImageTags?.first {
            return imageURL(itemID: id, kind: .backdrop, tag: tag, maxWidth: width)
        }
        if let parent = item.parentBackdropItemID, let tag = item.parentBackdropImageTags?.first {
            return imageURL(itemID: parent, kind: .backdrop, tag: tag, maxWidth: width)
        }
        return imageURL(itemID: id, kind: .primary, tag: item.imageTags?["Primary"], maxWidth: width)
    }

    func backdropURL(for item: BaseItemDto, width: Int = 2400) -> URL? {
        if let id = item.id, let tag = item.backdropImageTags?.first {
            return imageURL(itemID: id, kind: .backdrop, tag: tag, maxWidth: width)
        }
        if let parent = item.parentBackdropItemID, let tag = item.parentBackdropImageTags?.first {
            return imageURL(itemID: parent, kind: .backdrop, tag: tag, maxWidth: width)
        }
        return nil
    }

    // MARK: Playback

    /// Original-quality stream of the item's first media source.
    func streamURL(for item: BaseItemDto, playSessionID: String) -> URL? {
        guard let id = item.id else { return nil }
        let parameters = Paths.GetVideoStreamParameters(
            isStatic: true,
            playSessionID: playSessionID,
            mediaSourceID: item.mediaSources?.first?.id ?? id,
            deviceID: client.configuration.deviceID
        )
        return client.url(with: Paths.getVideoStream(itemID: id, parameters: parameters), queryAPIKey: true)
    }

    func reportStart(itemID: String, sessionID: String, position: Duration) async {
        _ = try? await client.send(Paths.reportPlaybackStart(.init(
            canSeek: true, isPaused: false, itemID: itemID, mediaSourceID: itemID,
            playMethod: .directPlay, playSessionID: sessionID, positionTicks: position.ticks
        )))
    }

    func reportProgress(itemID: String, sessionID: String, position: Duration, paused: Bool) async {
        _ = try? await client.send(Paths.reportPlaybackProgress(.init(
            canSeek: true, isPaused: paused, itemID: itemID, mediaSourceID: itemID,
            playMethod: .directPlay, playSessionID: sessionID, positionTicks: position.ticks
        )))
    }

    func reportStop(itemID: String, sessionID: String, position: Duration) async {
        _ = try? await client.send(Paths.reportPlaybackStopped(.init(
            itemID: itemID, mediaSourceID: itemID, playSessionID: sessionID, positionTicks: position.ticks
        )))
    }
}

extension Duration {
    /// Jellyfin ticks are 100 nanoseconds.
    var ticks: Int {
        Int(components.seconds) * 10_000_000 + Int(components.attoseconds / 100_000_000_000)
    }

    init(ticks: Int) {
        self = .nanoseconds(Int64(ticks) * 100)
    }

    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    /// 1:02:03 or 2:03.
    var clock: String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

extension BaseItemDto {

    var runtime: Duration? { runTimeTicks.map { Duration(ticks: $0) } }
    var resumePosition: Duration? {
        guard let ticks = userData?.playbackPositionTicks, ticks > 0 else { return nil }
        return Duration(ticks: ticks)
    }

    var progress: Double? {
        guard let played = userData?.playedPercentage, played > 0, played < 100 else { return nil }
        return played / 100
    }

    /// True for video at Ultra HD resolution, including wide 2.39:1 encodes.
    ///
    /// A series has no resolution of its own, so it counts when it carries a 4K tag.
    var is4K: Bool {
        if (width ?? 0) >= 3800 || (height ?? 0) >= 2100 { return true }
        return tags?.contains { $0.localizedCaseInsensitiveContains("4K") } ?? false
    }

    var isPlayed: Bool { userData?.isPlayed ?? false }
    var isFavorite: Bool { userData?.isFavorite ?? false }

    /// "S1 E4" for episodes.
    var episodeLabel: String? {
        guard type == .episode, let episode = indexNumber else { return nil }
        if let season = parentIndexNumber { return "S\(season) E\(episode)" }
        return "E\(episode)"
    }

    var cardTitle: String { (type == .episode ? seriesName : nil) ?? name ?? "" }

    var cardSubtitle: String? {
        if type == .episode {
            return [episodeLabel, name].compactMap(\.self).joined(separator: " · ")
        }
        return productionYear.map(String.init)
    }

    var runtimeLabel: String? {
        guard let runtime else { return nil }
        let minutes = Int(runtime.seconds / 60)
        guard minutes > 0 else { return nil }
        return minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(minutes) min"
    }

    var remainingLabel: String? {
        guard let runtime, let position = resumePosition else { return nil }
        let minutes = max(1, Int((runtime.seconds - position.seconds) / 60))
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m left" : "\(minutes)m left"
    }

    var isPlayable: Bool {
        switch type {
        case .movie, .episode, .video, .musicVideo, .trailer: true
        default: false
        }
    }
}

/// The series the server counts as 4K.
///
/// A series has no resolution of its own; the server decides from its episodes.
/// That answer only comes from a filtered query, so it is fetched once and kept
/// here for the poster badge.
@MainActor
@Observable
final class FourKIndex {

    static let shared = FourKIndex()

    private(set) var seriesIDs: Set<String> = []

    @ObservationIgnored
    private var loadedFor: String?
    @ObservationIgnored
    private var loadedAt: Date?

    func refresh(_ library: Library) async {
        if loadedFor == library.userID, let loadedAt, Date.now.timeIntervalSince(loadedAt) < 600 { return }
        loadedFor = library.userID
        loadedAt = .now

        if let page = try? await library.items(parentID: nil, types: [.series], only4K: true, limit: 2000) {
            seriesIDs = Set(page.items.compactMap(\.id))
        }
    }
}
