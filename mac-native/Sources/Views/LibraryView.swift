import JellyfinAPI
import SwiftUI

/// A paged grid or list for a library, folder, collection or the user's favorites,
/// with sorting and filtering.
struct LibraryView: View {

    enum Sort: String, CaseIterable, Identifiable {
        case name = "Name"
        case dateAdded = "Date Added"
        case releaseDate = "Release Date"
        case rating = "Rating"
        case runtime = "Runtime"
        case datePlayed = "Date Played"
        case random = "Random"

        var id: String { rawValue }

        var key: ItemSortBy {
            switch self {
            case .name: .sortName
            case .dateAdded: .dateCreated
            case .releaseDate: .premiereDate
            case .rating: .communityRating
            case .runtime: .runtime
            case .datePlayed: .datePlayed
            case .random: .random
            }
        }
    }

    enum Layout: String, CaseIterable, Identifiable {
        case grid, list
        var id: String { rawValue }
    }

    enum Watched: String, CaseIterable, Identifiable {
        case all = "All"
        case unplayed = "Unplayed"
        case played = "Played"
        var id: String { rawValue }
    }

    @Environment(\.library)
    private var library
    @Environment(PlayerModel.self)
    private var player
    @Environment(\.controlActiveState)
    private var activeState

    let parent: BaseItemDto?
    var title: String?
    var favoritesOnly = false
    /// Supplied for sidebar sections so their state outlives the view.
    var state: LibraryState?

    @State
    private var ownState = LibraryState()
    @State
    private var isLoadingMore = false
    @State
    private var options = QueryFiltersLegacy()
    @State
    private var totals: Library.Totals?
    @AppStorage(Prefs.posterSize)
    private var posterSize = Prefs.PosterSize.medium

    private var model: LibraryState { state ?? ownState }
    private var loader: Loader<Library.Page> { model.loader }

    private var columns: [GridItem] { posterSize.columns }
    private let pageSize = 100

    private var types: [BaseItemKind]? {
        if favoritesOnly { return [.movie, .series, .episode] }
        switch parent?.collectionType {
        case .movies: return [.movie]
        case .tvshows: return [.series]
        case .boxsets: return [.boxSet]
        default: break
        }
        return nil
    }


    var body: some View {
        LoadingView(loader: loader, retry: reload) { page in
            if page.items.isEmpty {
                ContentUnavailableView {
                    Label("Nothing Here", systemImage: "rectangle.on.rectangle.slash")
                } description: {
                    if model.hasFilters { Text("No items match the current filters.") }
                } actions: {
                    if model.hasFilters { Button("Clear Filters") { model.clearFilters() } }
                }
            } else {
                ScrollView {
                    if model.layout == .grid {
                        LazyVGrid(columns: columns, spacing: 22) {
                            ForEach(page.items, id: \.id) { item in
                                ItemLink(item: item) { ItemCard(item: item, shape: .poster) }
                                    .onAppear { if item.id == page.items.last?.id { loadMore() } }
                            }
                        }
                        .padding(24)
                    } else {
                        LazyVStack(spacing: 2) {
                            ForEach(page.items, id: \.id) { item in
                                ItemLink(item: item) { ListRow(item: item) }
                                    .onAppear { if item.id == page.items.last?.id { loadMore() } }
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                    }

                    if page.items.count < page.total {
                        ProgressView().padding(.bottom, 24)
                    }
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .remembersScroll(model.scroll)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle(title ?? parent?.name ?? "Library")
        .navigationSubtitle(subtitle)
        .environment(\.refreshUserData) { Task { await reload() } }
        .toolbar { toolbar }
        // The window publishes the library on screen to the menu bar.
        .onAppear { publishContext() }
        .onChange(of: options.genres) { publishContext() }
        .onChange(of: activeState) { _, state in
            // With several windows, the menu follows the one in front.
            if state == .key { publishContext() }
        }
        .onDisappear {
            if MenuBridge.shared.library?.state === model { MenuBridge.shared.library = nil }
        }
        .task(id: model.query) {
            // Coming back to a loaded view keeps its pages and scroll offset.
            guard model.loadedQuery != model.query || loader.value == nil else { return }
            model.scroll.offset = 0
            await reload()
            model.loadedQuery = model.query
        }
        .task(id: loader.loadedAt) {
            // Refreshed with the grid, so watched changes show up in the totals.
            guard let library, let countedTypes else { return }
            totals = try? await library.totals(parentID: parent?.id, types: countedTypes)
        }
        .task(id: parent?.id) {
            guard let library, options.genres == nil else { return }
            options = (try? await library.filters(parentID: parent?.id, types: types)) ?? QueryFiltersLegacy()
        }
    }

    /// The kind of item a library's totals count, for movie and show libraries.
    private var countedTypes: [BaseItemKind]? {
        guard !favoritesOnly else { return nil }
        switch parent?.collectionType {
        case .movies: return [.movie]
        case .tvshows: return [.series]
        default: return nil
        }
    }

    /// Whole-library totals when nothing is filtered, otherwise the number of matches.
    private var subtitle: String {
        guard let page = loader.value else { return "" }
        if !model.hasFilters, let totals {
            let noun = parent?.collectionType == .tvshows ? "shows" : "movies"
            return "\(totals.total) \(noun) · \(totals.played) played · \(totals.unplayed) unplayed"
        }
        return "\(page.total) \(model.hasFilters ? "matching" : "items")"
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        @Bindable var model = model

        if let parent, parent.type == .boxSet || parent.type == .playlist || parent.type == .folder {
            ToolbarItem { DownloadButton(item: parent) }
        }

        ToolbarItem {
            Button("Shuffle", systemImage: "shuffle") { shuffle() }
                .help("Play everything here in random order")
        }

        ToolbarItemGroup {
            Picker("Layout", selection: $model.layout) {
                Label("Grid", systemImage: "square.grid.2x2").tag(Layout.grid)
                Label("List", systemImage: "list.bullet").tag(Layout.list)
            }
            .pickerStyle(.segmented)

            Menu("Filter", systemImage: model.hasFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
                Picker("Watched", selection: $model.watched) {
                    ForEach(Watched.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                if !favoritesOnly {
                    Toggle("Favorites Only", isOn: $model.favorites)
                }
                Toggle("4K Only", isOn: $model.only4K)
                Divider()
                filterMenu("Genres", values: options.genres ?? [], selection: $model.genres)
                filterMenu("Years", values: (options.years ?? []).sorted(by: >).map(String.init), selection: $model.years)
                filterMenu("Ratings", values: options.officialRatings ?? [], selection: $model.ratings)
                filterMenu("Tags", values: options.tags ?? [], selection: $model.tags)
                Menu("Starts With") {
                    Toggle("Any", isOn: Binding(get: { model.letter == nil }, set: { if $0 { model.letter = nil } }))
                    ForEach(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init), id: \.self) { letter in
                        Toggle(letter, isOn: Binding(
                            get: { model.letter == letter },
                            set: { model.letter = $0 ? letter : nil }
                        ))
                    }
                }
                if model.hasFilters {
                    Divider()
                    Button("Clear Filters") { model.clearFilters() }
                }
            }

            Menu("Sort", systemImage: "arrow.up.arrow.down") {
                Picker("Sort By", selection: $model.sort) {
                    ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                Divider()
                Picker("Order", selection: $model.descending) {
                    Text("Ascending").tag(false)
                    Text("Descending").tag(true)
                }
                .pickerStyle(.inline)
            }
        }
    }

    private func filterMenu(_ title: String, values: [String], selection: Binding<Set<String>>) -> some View {
        Menu(selection.wrappedValue.isEmpty ? title : "\(title) (\(selection.wrappedValue.count))") {
            ForEach(values, id: \.self) { value in
                Toggle(value, isOn: Binding(
                    get: { selection.wrappedValue.contains(value) },
                    set: { on in
                        if on { selection.wrappedValue.insert(value) } else { selection.wrappedValue.remove(value) }
                    }
                ))
            }
        }
        .disabled(values.isEmpty)
    }

    private func publishContext() {
        MenuBridge.shared.library = LibraryContext(
            state: model, genres: options.genres ?? [], years: (options.years ?? []).sorted(by: >).map(String.init),
            favoritesLocked: favoritesOnly, shuffle: shuffle
        )
    }

    // MARK: Loading

    /// Whether the listing looks inside sub-folders.
    ///
    /// A typed library (Movies, TV Shows) and Favorites search everything beneath
    /// them. A collection, playlist or folder lists only its direct children, so a
    /// series appears once instead of alongside all its seasons and episodes.
    private var isRecursive: Bool { favoritesOnly || types != nil }

    /// A collection opened with the default sort and no filters shows its grouped
    /// contents; any sort or filter falls back to a plain list of its items.
    private var showsGroupedCollection: Bool {
        parent?.type == .boxSet && !model.hasFilters && model.sort == .name && !model.descending
    }

    private func fetch(start: Int, limit: Int? = nil, sort: Sort? = nil) async throws -> Library.Page {
        guard let library else { throw ReelfinError("Not signed in.") }
        if showsGroupedCollection, let id = parent?.id {
            return start == 0 ? try await library.collectionContents(of: id) : Library.Page(items: [], total: 0)
        }
        if model.only4K {
            return start == 0 ? try await fetch4K(library) : Library.Page(items: [], total: 0)
        }
        return try await query(library, start: start, limit: limit ?? pageSize, sort: sort)
    }

    /// One server query with the current sort and filters.
    private func query(
        _ library: Library, start: Int, limit: Int, sort: Sort? = nil, only4K: Bool = false, extraTags: [String] = []
    ) async throws -> Library.Page {
        try await library.items(
            parentID: parent?.id,
            types: types,
            sortBy: (sort ?? model.sort).key,
            descending: model.descending,
            favoritesOnly: favoritesOnly || model.favorites,
            unplayedOnly: model.watched == .unplayed,
            playedOnly: model.watched == .played,
            genres: Array(model.genres),
            years: model.years.compactMap(Int.init),
            ratings: Array(model.ratings),
            tags: Array(model.tags) + extraTags,
            startsWith: model.letter,
            only4K: only4K,
            recursive: isRecursive,
            start: start,
            limit: limit
        )
    }

    /// "4K Only" means Ultra HD by resolution, or carrying a 4K tag. A series has
    /// no resolution, so the tag is the only way it can match. The server cannot
    /// combine the two in one query, so both run and their results are merged.
    private func fetch4K(_ library: Library) async throws -> Library.Page {
        var tagNames = (options.tags ?? []).filter { $0.localizedCaseInsensitiveContains("4K") }
        if options.tags == nil {
            let loaded = try? await library.filters(parentID: parent?.id, types: types)
            tagNames = (loaded?.tags ?? []).filter { $0.localizedCaseInsensitiveContains("4K") }
        }

        async let byResolution = query(library, start: 0, limit: 2000, only4K: true)
        var merged = try await byResolution.items
        var seen = Set(merged.compactMap(\.id))

        // The server matches any of the listed tags, so each 4K tag is asked for separately
        // only when the user has not already narrowed by tags of their own.
        if !tagNames.isEmpty, model.tags.isEmpty {
            let tagged = try await query(library, start: 0, limit: 2000, extraTags: tagNames).items
            for item in tagged where item.id.map({ seen.insert($0).inserted }) ?? false {
                merged.append(item)
            }
        }

        // Keep one consistent order after merging two sorted lists.
        if model.sort == .name {
            merged.sort {
                let order = ($0.sortName ?? $0.name ?? "").localizedStandardCompare($1.sortName ?? $1.name ?? "")
                return model.descending ? order == .orderedDescending : order == .orderedAscending
            }
        }
        return Library.Page(items: merged, total: merged.count)
    }

    private func reload() async {
        await loader.load { try await fetch(start: 0) }
    }

    private func loadMore() {
        guard !isLoadingMore, let page = loader.value, page.items.count < page.total else { return }
        isLoadingMore = true
        let expected = model.query

        Task {
            defer { isLoadingMore = false }
            guard let next = try? await fetch(start: page.items.count), expected == model.query else { return }
            loader.update {
                $0.items.append(contentsOf: next.items)
                $0.total = next.total
            }
        }
    }

    /// Plays what is shown, in random order. Series and collections expand to their videos.
    private func shuffle() {
        guard let library else { return }
        Task {
            let videos = try? await library.items(
                parentID: parent?.id,
                types: [.movie, .episode, .video],
                sortBy: .random,
                favoritesOnly: favoritesOnly || model.favorites,
                unplayedOnly: model.watched == .unplayed,
                playedOnly: model.watched == .played,
                genres: Array(model.genres),
                years: model.years.compactMap(Int.init),
                ratings: Array(model.ratings),
                tags: Array(model.tags),
                limit: 200
            ).items
            guard let videos, let first = videos.first else { return }
            player.play(first, library: library, queue: Array(videos.dropFirst()), fromBeginning: true)
        }
    }
}

/// The library screen the menu bar's Library menu acts on.
@MainActor
@Observable
final class MenuBridge {
    static let shared = MenuBridge()
    var library: LibraryContext?
}

/// The visible library screen, for the Library menu in the menu bar.
struct LibraryContext {
    let state: LibraryState
    let genres: [String]
    let years: [String]
    let favoritesLocked: Bool
    let shuffle: () -> Void
}

/// Menu bar access to the layout, sort and filters of the library on screen.
struct LibraryCommands: Commands {

    private let bridge = MenuBridge.shared
    private var context: LibraryContext? { bridge.library }

    var body: some Commands {
        CommandMenu("Library") {
            if let context {
                let state = context.state

                Button("Shuffle") { context.shuffle() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button("Show as Grid") { state.layout = .grid }
                    .keyboardShortcut("1", modifiers: .command)
                    .disabled(state.layout == .grid)
                Button("Show as List") { state.layout = .list }
                    .keyboardShortcut("2", modifiers: .command)
                    .disabled(state.layout == .list)
                Divider()
                Menu("Sort By") {
                    ForEach(LibraryView.Sort.allCases) { sort in
                        Toggle(sort.rawValue, isOn: Binding(get: { state.sort == sort }, set: { if $0 { state.sort = sort } }))
                    }
                    Divider()
                    Toggle("Descending", isOn: Binding(get: { state.descending }, set: { state.descending = $0 }))
                }
                Menu("Watched") {
                    ForEach(LibraryView.Watched.allCases) { option in
                        Toggle(option.rawValue, isOn: Binding(get: { state.watched == option }, set: { if $0 { state.watched = option } }))
                    }
                }
                if !context.favoritesLocked {
                    Toggle("Favorites Only", isOn: Binding(get: { state.favorites }, set: { state.favorites = $0 }))
                }
                Toggle("4K Only", isOn: Binding(get: { state.only4K }, set: { state.only4K = $0 }))
                Menu("Genres") {
                    ForEach(context.genres, id: \.self) { genre in
                        Toggle(genre, isOn: Binding(
                            get: { state.genres.contains(genre) },
                            set: { if $0 { state.genres.insert(genre) } else { state.genres.remove(genre) } }
                        ))
                    }
                }
                .disabled(context.genres.isEmpty)
                Menu("Years") {
                    ForEach(context.years, id: \.self) { year in
                        Toggle(year, isOn: Binding(
                            get: { state.years.contains(year) },
                            set: { if $0 { state.years.insert(year) } else { state.years.remove(year) } }
                        ))
                    }
                }
                .disabled(context.years.isEmpty)
                Divider()
                Button("Clear Filters") { state.clearFilters() }
                    .disabled(!state.hasFilters)
            } else {
                Text("Open a library to sort and filter")
            }
        }
    }
}

/// One line of the list layout.
private struct ListRow: View {

    @Environment(\.library)
    private var library

    let item: BaseItemDto

    @State
    private var hovered = false

    var body: some View {
        HStack(spacing: 14) {
            Color.clear
                .frame(width: 54, height: 81)
                .overlay { Artwork(url: library?.posterURL(for: item, width: 160), systemImage: item.type == .series ? "tv" : "film") }
                .clipShape(.rect(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.cardTitle).font(.headline).lineLimit(1)
                    if item.isPlayed {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).font(.caption)
                    }
                    if item.isFavorite {
                        Image(systemName: "heart.fill").foregroundStyle(.pink).font(.caption)
                    }
                }
                Text([item.cardSubtitle, item.runtimeLabel, item.officialRating, item.genres?.prefix(2).joined(separator: ", ")]
                    .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "  ·  "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let overview = item.overview {
                    Text(overview).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if let rating = item.communityRating {
                Text(String(format: "★ %.1f", rating)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(hovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 10))
        .contentShape(.rect)
        .onHover { hovered = $0 }
    }
}
