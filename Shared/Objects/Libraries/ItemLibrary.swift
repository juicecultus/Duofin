//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import Combine
import Defaults
import JellyfinAPI
import SwiftUI

@MainActor
struct ItemLibrary: MediaLibrary, SearchablePagingLibrary, WithRandomElementLibrary {

    struct Environment: WithDefaultValue {

        var grouping: BaseItemDto.Grouping?
        var filters: ItemFilterCollection
        /// Only Ultra HD video, as the server classifies it.
        var only4K = false

        static let `default`: Self = .init(
            grouping: nil,
            filters: .default
        )
    }

    let environment: Environment?
    let filterViewModel: FilterViewModel
    @SharedBaseItem
    var parent: BaseItemDto

    init(
        parent: BaseItemDto,
        filters: ItemFilterCollection? = nil,
        staticFilters: ItemFilterCollection = .default
    ) {
        var filters = filters ?? .default

        if let id = parent.id, Defaults[.Customization.Library.rememberSort] {
            let storedFilters = StoredValues[.User.libraryFilters(parentID: id)]

            filters.sortBy = storedFilters.sortBy
            filters.sortOrder = storedFilters.sortOrder
        }

        self.environment = .init(
            grouping: parent.groupings?.defaultSelection,
            filters: staticFilters.union(filters)
        )
        self.filterViewModel = .init(
            parent: parent,
            currentFilters: filters,
            staticFilters: staticFilters
        )
        self.parent = parent
    }

    func makeMenuContent(environment: Binding<Environment>) -> AnyView {
        Group {
            if let groupings = parent.groupings, groupings.elements.isNotEmpty {
                Picker(
                    selection: environment.map(
                        getter: { $0.grouping },
                        setter: {
                            .init(
                                grouping: $0,
                                filters: environment.wrappedValue.filters,
                                only4K: environment.wrappedValue.only4K
                            )
                        }
                    )
                ) {
                    ForEach(groupings.elements) { grouping in
                        Text(grouping.displayTitle)
                            .tag(grouping as BaseItemDto.Grouping?)
                    }
                } label: {
                    Text(L10n.grouping)

                    if let grouping = environment.wrappedValue.grouping {
                        Text(grouping.displayTitle)
                    }
                }
                .pickerStyle(.menu)
            }

            Toggle(
                "4K Only",
                systemImage: "4k.tv",
                isOn: environment.map(
                    getter: { $0.only4K },
                    setter: {
                        .init(
                            grouping: environment.wrappedValue.grouping,
                            filters: environment.wrappedValue.filters,
                            only4K: $0
                        )
                    }
                )
            )
        }
        .eraseToAnyView()
    }

    func makeLibraryBody(
        viewModel: PagingLibraryViewModel<Self>,
        @ViewBuilder content: @escaping () -> some View
    ) -> AnyView {
        ItemLibraryBody(
            filterViewModel: filterViewModel,
            viewModel: viewModel,
            content: content
        )
        .eraseToAnyView()
    }

    func libraryStyleOptions(environment: Environment) -> LibraryStyleOptions {
        let itemTypes = environment.filters.itemTypes.isEmpty ?
            parent.supportedItemTypes(for: environment.grouping) :
            environment.filters.itemTypes

        return BaseItemKind.libraryStyleOptions(for: itemTypes)
    }

    func retrievePage(
        environment: Environment,
        pageState: LibraryPageState
    ) async throws -> [ItemPatch] {
        var parameters = attachPage(
            to: attachFilters(
                to: makeBaseItemParameters(environment: environment),
                using: environment.filters
            ),
            pageState: pageState
        )
        parameters.userID = pageState.userSession.user.id
        if environment.only4K { parameters.isIs4K = true }

        if showsGroupedCollection(environment: environment) {
            return try await groupedCollectionPage(environment: environment, pageState: pageState)
        }

        let request = Paths.getItems(parameters: parameters)
        let response = try await pageState.userSession.client.send(request)

        return try pageState.items(from: response)
    }

    /// A collection opened with the default sort and no filters shows its grouped
    /// contents; any sort or filter falls back to a plain list of its items.
    private func showsGroupedCollection(environment: Environment) -> Bool {
        parent.libraryType == .boxSet &&
            !environment.only4K &&
            !environment.filters.hasQueryableFilters &&
            environment.filters.sortBy == [.sortName] &&
            environment.filters.sortOrder == [.ascending]
    }

    /// What a collection shows: other collections that share its movies as single
    /// tiles, then the movies and series that belong to no other collection.
    ///
    /// The server can group a collection's movies, but it then lists the collection
    /// inside itself and hides its ungrouped movies there, so the grouping is
    /// assembled here from plain queries.
    private func groupedCollectionPage(
        environment: Environment,
        pageState: LibraryPageState
    ) async throws -> [ItemPatch] {
        guard pageState.pageOffset == 0, let collectionID = parent.id else {
            return try pageState.items(assembled: BaseItemDtoQueryResult(items: []))
        }

        let session = pageState.userSession
        let client = session.client

        var direct = makeBaseItemParameters(environment: environment)
        direct.userID = session.user.id
        direct.isRecursive = false
        direct.limit = 1000

        var grouped = direct
        grouped.isRecursive = true
        grouped.includeItemTypes = nil
        grouped.excludeItemTypes = [.season, .episode]
        grouped.isCollapseBoxSetItems = true

        async let directItems = client.send(Paths.getItems(parameters: direct)).value.items
        async let groupedItems = client.send(Paths.getItems(parameters: grouped)).value.items

        let children = try await directItems ?? []
        let nested = try await (groupedItems ?? []).filter { $0.type == .boxSet && $0.id != collectionID }

        // Which direct children already sit inside one of the nested collections.
        let members = try await withThrowingTaskGroup(of: [String].self) { group in
            for collection in nested {
                guard let id = collection.id else { continue }

                var parameters = Paths.GetItemsParameters()
                parameters.userID = session.user.id
                parameters.parentID = id
                parameters.isRecursive = false
                parameters.limit = 1000
                parameters.enableUserData = false
                let request = Paths.getItems(parameters: parameters)
                group.addTask {
                    try await client.send(request).value.items?.compactMap(\.id) ?? []
                }
            }
            var all = Set<String>()
            for try await ids in group { all.formUnion(ids) }
            return all
        }

        let nestedIDs = Set(nested.compactMap(\.id))
        let loose = children.filter { item in
            guard let id = item.id else { return true }

            return !nestedIDs.contains(id) && !members.contains(id)
        }
        let combined = (nested + loose).sorted {
            ($0.sortName ?? $0.name ?? "").localizedStandardCompare($1.sortName ?? $1.name ?? "") == .orderedAscending
        }
        return try pageState.items(assembled: BaseItemDtoQueryResult(items: combined, totalRecordCount: combined.count))
    }

    func retrieveRandomElement(
        environment: Environment,
        pageState: LibraryPageState
    ) async throws -> ItemPatch? {
        var parameters = attachFilters(
            to: makeBaseItemParameters(environment: environment),
            using: environment.filters
        )
        parameters.limit = 1
        parameters.sortBy = [.random]
        parameters.userID = pageState.userSession.user.id
        if environment.only4K { parameters.isIs4K = true }

        let request = Paths.getItems(parameters: parameters)
        let response = try await pageState.userSession.client.send(request)

        return try pageState.items(from: response).first
    }

    func retrieveSearchPage(
        query: String,
        environment: Environment,
        pageState: LibraryPageState
    ) async throws -> [ItemPatch] {
        var parameters = attachPage(
            to: attachFilters(
                to: makeBaseItemParameters(environment: environment),
                using: environment.filters
            ),
            pageState: pageState
        )
        parameters.searchTerm = filterViewModel.staticFilters.query ?? query
        parameters.userID = pageState.userSession.user.id
        if environment.only4K { parameters.isIs4K = true }

        let request = Paths.getItems(parameters: parameters)
        let response = try await pageState.userSession.client.send(request)

        return try pageState.items(from: response)
    }

    private func makeBaseItemParameters(environment: Environment) -> Paths.GetItemsParameters {
        var parameters = Paths.GetItemsParameters()
        parameters.enableUserData = true
        parameters.fields = PosterSubtitleField.itemFields
        parameters.includeItemTypes = parent.supportedItemTypes(for: environment.grouping)
        parameters.isRecursive = parent.isRecursiveCollection(for: environment.grouping)
        parameters.sortBy = [.name]
        parameters.sortOrder = [.ascending]

        guard let parentID = parent.id else { return parameters }

        if parent.isFolderCollection {
            parameters.parentID = parentID
            parameters.isRecursive = nil
            return parameters
        }

        switch parent.libraryType {
        case .person:
            parameters.personIDs = [parentID]

        case .studio:
            parameters.studioIDs = [parentID]

        default:
            parameters.parentID = parentID
        }

        return parameters
    }

    func materialize(_ page: [ItemPatch], pageState: LibraryPageState) throws -> [ItemEntry] {
        try page.compactMap { patch in
            if let type = patch.value.collectionType, !CollectionType.supportedCases.contains(type) {
                return nil
            }
            guard let record = try pageState.userSession.items.merge(patch, token: pageState.itemRequest) else {
                return nil
            }

            return ItemEntry(item: record, occurrence: patch.value.playlistItemID)
        }
    }

    func includes(_ element: ItemEntry, environment: Environment) -> Bool {
        element.item.confirmedUserData?.matches(environment.filters.traits) != false
    }

    func shouldRefreshForUserDataChange(environment: Environment) -> Bool {
        environment.filters.traits.contains {
            switch $0 {
            case .isFavorite, .isPlayed, .isUnplayed, .isResumable, .likes, .dislikes, .isFavoriteOrLikes: true
            default: false
            }
        } || environment.filters.sortBy.contains {
            switch $0 {
            case .datePlayed, .playCount, .isUnplayed, .isPlayed, .isFavoriteOrLiked, .seriesDatePlayed: true
            default: false
            }
        }
    }

    private func attachFilters(
        to parameters: Paths.GetItemsParameters,
        using filters: ItemFilterCollection
    ) -> Paths.GetItemsParameters {
        var parameters = parameters
        parameters.audioLanguages = filters.audioLanguages.map(\.value)
        parameters.filters = filters.traits
        parameters.genres = filters.genres.map(\.value)
        parameters.officialRatings = filters.officialRatings.map(\.value)
        parameters.sortBy = filters.sortBy
        parameters.sortOrder = filters.sortOrder
        parameters.subtitleLanguages = filters.subtitleLanguages.map(\.value)
        parameters.tags = filters.tags.map(\.value)
        parameters.years = filters.years.compactMap { Int($0.value) }

        parameters.isMovie = filters.categories.contains(.movies) ? true : nil
        parameters.isSeries = filters.categories.contains(.series) ? true : nil
        parameters.isNews = filters.categories.contains(.news) ? true : nil
        parameters.isKids = filters.categories.contains(.kids) ? true : nil
        parameters.isSports = filters.categories.contains(.sports) ? true : nil

        if let query = filters.query {
            parameters.searchTerm = query
        }

        if filters.itemTypes.isNotEmpty {
            parameters.includeItemTypes = filters.itemTypes
        }

        if let letter = filters.letter.first {
            if letter.value == "#" {
                parameters.nameLessThan = "A"
            } else {
                parameters.nameStartsWith = letter.value
            }
        }

        return parameters
    }

    private func attachPage(
        to parameters: Paths.GetItemsParameters,
        pageState: LibraryPageState
    ) -> Paths.GetItemsParameters {
        var parameters = parameters
        parameters.limit = pageState.pageSize
        parameters.startIndex = pageState.pageOffset
        return parameters
    }
}

private struct ItemLibraryBody<Content: View>: View {

    @Default(.Customization.Library.enabledDrawerFilters)
    private var enabledDrawerFilters

    @Router
    private var router

    @ObservedObject
    private var viewModel: PagingLibraryViewModel<ItemLibrary>

    private let content: Content
    private let filterViewModel: FilterViewModel

    private var filterTypes: [ItemFilterType] {
        enabledDrawerFilters.filter { !filterViewModel.staticFilters.containsFilters(ofType: $0) }
    }

    init(
        filterViewModel: FilterViewModel,
        viewModel: PagingLibraryViewModel<ItemLibrary>,
        @ViewBuilder content: () -> Content
    ) {
        self.filterViewModel = filterViewModel
        self.viewModel = viewModel
        self.content = content()
    }

    var body: some View {
        content
            .onFirstAppear {
                Task {
                    await filterViewModel.getQueryFilters()
                }
            }
            .onChange(of: filterViewModel.currentFilters) {
                rememberSort(from: filterViewModel.currentFilters)
            }
            .onReceive(
                filterViewModel.$currentFilters
                    .map { filterViewModel.staticFilters.union($0) }
                    .removeDuplicates()
                    .debounce(for: 1, scheduler: RunLoop.main)
            ) { filters in
                guard viewModel.environment.filters != filters else { return }

                viewModel.environment.filters = filters
            }
            #if os(tvOS)
            .filterBar(
                viewModel: filterViewModel,
                types: filterTypes
            )
            #endif
            .letterPickerBar(filterViewModel: filterViewModel)
            #if os(tvOS)
            .background(alignment: .top) {
                if !router.isRootOfPath {
                    FocusedPosterCinematicBackgroundView()
                }
            }
            #else
            .navigationBarFilterDrawer(
                viewModel: filterViewModel,
                types: filterTypes
            )
            #endif
    }

    private func rememberSort(from filters: ItemFilterCollection) {
        guard let id = viewModel.library.parent.id,
              Defaults[.Customization.Library.rememberSort]
        else { return }

        let storedFilters = StoredValues[.User.libraryFilters(parentID: id)]
            .mutating(\.sortBy, with: filters.sortBy)
            .mutating(\.sortOrder, with: filters.sortOrder)

        StoredValues[.User.libraryFilters(parentID: id)] = storedFilters
    }
}
