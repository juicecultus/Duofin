import JellyfinAPI
import SwiftUI

enum Route: Hashable {
    case item(BaseItemDto)
    case library(BaseItemDto)

    static func forItem(_ item: BaseItemDto) -> Route {
        switch item.type {
        case .collectionFolder, .folder, .boxSet, .userView, .playlist: .library(item)
        default: .item(item)
        }
    }
}

enum SidebarSection: Hashable {
    case home
    case search
    case favorites
    case downloads
    case view(BaseItemDto)

    var id: String {
        switch self {
        case .home: "home"
        case .search: "search"
        case .favorites: "favorites"
        case .downloads: "downloads"
        case let .view(item): "view-\(item.id ?? "")"
        }
    }
}

struct MainView: View {

    @Environment(\.library)
    private var library

    /// An item to show straight away, for "Open in New Window".
    var initialItemID: String?
    @Environment(AppSession.self)
    private var session

    @State
    private var selection: SidebarSection? = .home
    @State
    private var paths: [String: NavigationPath] = [:]
    @State
    private var store = SectionStore()
    @Environment(PlayerModel.self)
    private var player
    @State
    private var views = Loader<[BaseItemDto]>()

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    Label("Home", systemImage: "house").tag(SidebarSection.home)
                    Label("Search", systemImage: "magnifyingglass").tag(SidebarSection.search)
                    Label("Favorites", systemImage: "heart").tag(SidebarSection.favorites)
                    Label("Downloads", systemImage: "arrow.down.circle")
                        .badge(DownloadManager.shared.records.count)
                        .tag(SidebarSection.downloads)
                }
                Section("Libraries") {
                    ForEach(views.value ?? [], id: \.id) { view in
                        Label(view.name ?? "Library", systemImage: icon(for: view))
                            .tag(SidebarSection.view(view))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
            .safeAreaInset(edge: .bottom) { accountChip }
        } detail: {
            // One stack is mounted at a time so only the visible section feeds the
            // window toolbar. Each section's path, data and scroll offset live in
            // `paths` and `store`, so switching back restores them without a reload.
            if let selection {
                NavigationStack(path: path(for: selection)) {
                    root(for: selection)
                        .navigationDestination(for: Route.self) { route in
                            switch route {
                            case let .item(item): ItemDetailView(item: item)
                            case let .library(parent): LibraryView(parent: parent)
                            }
                        }
                }
                .id(selection.id)
            }
        }
        .accessibilityHidden(player.item != nil && !player.isInPictureInPicture)
        .task { await loadViews() }
    }

    private func loadViews() async {
        guard let library else { return }
        if let initialItemID, paths["home"] == nil, let item = try? await library.item(initialItemID) {
            var path = NavigationPath()
            path.append(Route.forItem(item))
            paths["home"] = path
        }
        await views.load { try await library.views() }
        await FourKIndex.shared.refresh(library)
    }

    private func path(for section: SidebarSection) -> Binding<NavigationPath> {
        Binding {
            paths[section.id] ?? NavigationPath()
        } set: {
            paths[section.id] = $0
        }
    }

    @ViewBuilder
    private func root(for section: SidebarSection) -> some View {
        switch section {
        case .home: HomeView(views: views.value ?? [], state: store.home)
        case .search: SearchView(state: store.search)
        case .favorites: LibraryView(parent: nil, title: "Favorites", favoritesOnly: true, state: store.library(section.id))
        case .downloads: DownloadsView()
        case let .view(view): LibraryView(parent: view, state: store.library(section.id))
        }
    }

    private func icon(for view: BaseItemDto) -> String {
        switch view.collectionType {
        case .movies: "film"
        case .tvshows: "tv"
        case .music: "music.note"
        case .boxsets: "rectangle.stack"
        case .homevideos: "video"
        case .livetv: "antenna.radiowaves.left.and.right"
        default: "folder"
        }
    }

    private var accountChip: some View {
        Menu {
            if let user = session.user {
                Text(user.serverName ?? user.serverURL.host() ?? "Server")
            }
            SettingsLink { Label("Settings…", systemImage: "gearshape") }
            Divider()
            Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right") { session.signOut() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text(session.user?.userName ?? "")
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
        .padding(10)
    }
}

/// State of the sidebar sections' root screens, kept while they are off screen.
@MainActor
@Observable
final class SectionStore {

    let home = HomeState()
    let search = SearchState()
    private var libraries: [String: LibraryState] = [:]

    func library(_ id: String) -> LibraryState {
        if let state = libraries[id] { return state }
        let state = LibraryState()
        libraries[id] = state
        return state
    }
}

@MainActor
@Observable
final class HomeState {
    let loader = Loader<HomeView.Content>()
    let scroll = ScrollMemory()
}

@MainActor
@Observable
final class SearchState {
    var query = ""
    var loadedQuery: String?
    let loader = Loader<[BaseItemDto]>()
    let scroll = ScrollMemory()
}

@MainActor
@Observable
final class LibraryState {
    var sort = LibraryView.Sort(rawValue: Prefs.string(Prefs.defaultSort)) ?? .name
    /// Dates and ratings read best newest or highest first.
    var descending = [.dateAdded, .releaseDate, .rating].contains(LibraryView.Sort(rawValue: Prefs.string(Prefs.defaultSort)) ?? .name)
    var watched = LibraryView.Watched.all
    var favorites = false
    var only4K = false
    var genres: Set<String> = []
    var years: Set<String> = []
    var ratings: Set<String> = []
    var tags: Set<String> = []
    var letter: String?
    var layout = LibraryView.Layout.grid
    var loadedQuery: String?
    let loader = Loader<Library.Page>()

    var hasFilters: Bool {
        watched != .all || favorites || only4K || !genres.isEmpty || !years.isEmpty || !ratings.isEmpty || !tags.isEmpty || letter != nil
    }

    /// Changes whenever the server query would.
    var query: String {
        [sort.rawValue, String(descending), watched.rawValue, String(favorites), String(only4K), genres.sorted().joined(separator: ","),
         years.sorted().joined(separator: ","), ratings.sorted().joined(separator: ","), tags.sorted().joined(separator: ","),
         letter ?? ""].joined(separator: "|")
    }

    func clearFilters() {
        watched = .all
        favorites = false
        only4K = false
        genres = []
        years = []
        ratings = []
        tags = []
        letter = nil
    }
    let scroll = ScrollMemory()
}

/// Remembers a scroll view's vertical offset and restores it when the view returns.
@MainActor
final class ScrollMemory {
    var offset: CGFloat = 0
}

private struct RemembersScroll: ViewModifier {

    let memory: ScrollMemory

    @State
    private var position = ScrollPosition()
    @State
    private var restored = false

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y + $0.contentInsets.top }) { _, offset in
                if restored { memory.offset = offset }
            }
            .onAppear {
                if memory.offset > 0 { position.scrollTo(y: memory.offset) }
                Task { restored = true }
            }
    }
}

extension View {
    func remembersScroll(_ memory: ScrollMemory) -> some View {
        modifier(RemembersScroll(memory: memory))
    }
}

// MARK: Home

struct HomeView: View {

    struct Content {
        var resume: [BaseItemDto] = []
        var nextUp: [BaseItemDto] = []
        var latest: [(view: BaseItemDto, items: [BaseItemDto])] = []
    }

    @Environment(\.library)
    private var library
    @Environment(PlayerModel.self)
    private var player

    let views: [BaseItemDto]
    let state: HomeState

    @AppStorage(Prefs.homeContinue)
    private var showContinue = true
    @AppStorage(Prefs.homeNextUp)
    private var showNextUp = true
    @AppStorage(Prefs.homeLatest)
    private var showLatest = true

    private var loader: Loader<Content> { state.loader }

    var body: some View {
        LoadingView(loader: loader, retry: load) { content in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    if showContinue { Shelf(title: "Continue Watching", items: content.resume, shape: .landscape) }
                    if showNextUp { Shelf(title: "Next Up", items: content.nextUp, shape: .landscape) }
                    ForEach(showLatest ? content.latest : [], id: \.view.id) { entry in
                        Shelf(
                            title: "Latest in \(entry.view.name ?? "Library")",
                            items: entry.items,
                            shape: entry.view.collectionType == .homevideos ? .landscape : .poster,
                            seeAll: .library(entry.view)
                        )
                    }
                }
                .padding(.vertical, 20)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .remembersScroll(state.scroll)
        }
        .navigationTitle("Home")
        .environment(\.refreshUserData) { Task { await load() } }
        .toolbar {
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }
                    .keyboardShortcut("r")
            }
        }
        .task(id: views.map(\.id)) {
            // Returning to Home keeps what was loaded unless it is over a minute old.
            if let loadedAt = loader.loadedAt, loader.value != nil,
               Date.now.timeIntervalSince(loadedAt) < 60, !views.isEmpty, !(loader.value?.latest.isEmpty ?? true)
            { return }
            await load()
        }
        .onChange(of: player.item == nil) { _, closed in
            if closed { Task { await load() } }
        }
    }

    private func load() async {
        guard let library else { return }
        let views = views.filter { [.movies, .tvshows, .homevideos, nil].contains($0.collectionType) }

        await loader.load {
            async let resume = library.resume()
            async let nextUp = library.nextUp()
            let latest = try await withThrowingTaskGroup(of: (Int, [BaseItemDto]).self) { group in
                for (index, view) in views.enumerated() {
                    group.addTask { try await (index, library.latest(in: view.id)) }
                }
                var rows = [Int: [BaseItemDto]]()
                for try await (index, items) in group { rows[index] = items }
                return views.enumerated().map { (view: $1, items: rows[$0] ?? []) }
            }
            return try await Content(resume: resume, nextUp: nextUp, latest: latest)
        }
    }
}

// MARK: Search

struct SearchView: View {

    @Environment(\.library)
    private var library

    @Bindable
    var state: SearchState

    private var query: String { state.query }
    private var loader: Loader<[BaseItemDto]> { state.loader }

    @AppStorage(Prefs.posterSize)
    private var posterSize = Prefs.PosterSize.medium
    private var columns: [GridItem] { posterSize.columns }

    var body: some View {
        Group {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                ContentUnavailableView("Search Your Library", systemImage: "magnifyingglass", description: Text("Find movies, shows and episodes."))
            } else {
                LoadingView(loader: loader, retry: search) { items in
                    if items.isEmpty {
                        ContentUnavailableView.search(text: query)
                    } else {
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: 22) {
                                ForEach(items, id: \.id) { item in
                                    ItemLink(item: item) { ItemCard(item: item, shape: .poster) }
                                }
                            }
                            .padding(24)
                        }
                        .scrollEdgeEffectStyle(.soft, for: .top)
                        .remembersScroll(state.scroll)
                    }
                }
            }
        }
        .navigationTitle("Search")
        .searchable(text: $state.query, placement: .toolbar, prompt: "Movies, shows, episodes")
        .task(id: query) {
            guard state.loadedQuery != query else { return }
            // Debounce typing.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            state.scroll.offset = 0
            await search()
            state.loadedQuery = query
        }
    }

    private func search() async {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard let library, !term.isEmpty else { return }
        await loader.load {
            try await library.items(
                parentID: nil, types: [.movie, .series, .episode, .boxSet], searchTerm: term, limit: 60
            ).items
        }
    }
}
