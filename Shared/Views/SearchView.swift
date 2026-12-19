//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import Defaults
import SwiftUI

struct SearchView: View {

    @Default(.Customization.Search.enabledDrawerFilters)
    private var enabledDrawerFilters

    #if os(iOS)
    @EnvironmentObject
    private var tabCoordinator: TabCoordinator
    #endif

    @FocusState
    private var isSearchFocused: Bool

    #if os(tvOS)
    @FocusState
    private var focusedFilter: FilterTrack.FocusTarget?
    #endif

    @State
    private var searchQuery = ""

    @StateObject
    private var focusCoordinator: FocusCoordinator = .init()
    @StateObject
    private var viewModel = SearchViewModel()

    @TabItemSelected
    private var tabItemSelected

    private var suggestionsView: some View {
        VStack(spacing: 20) {
            ForEach(viewModel.suggestions) { item in
                Button(item.displayTitle) {
                    searchQuery = item.displayTitle
                }
                #if os(tvOS)
                .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                #endif
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                #if os(tvOS)
                if enabledDrawerFilters.isNotEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 20) {
                            FilterTrack(viewModel: viewModel.filterViewModel, types: enabledDrawerFilters, focus: $focusedFilter)
                        }
                    }
                    .scrollClipDisabled()
                    .scrollIndicators(.hidden)
                    .frame(height: 64)
                    .coordinatedFocusScope(
                        $focusedFilter,
                        values: enabledDrawerFilters.map(FilterTrack.FocusTarget.filter) +
                            (viewModel.filterViewModel.hasActiveFilters ? [.reset] : [])
                    )
                    .edgePadding(.horizontal)
                    .padding(.vertical, EdgeInsets.itemSpacing)
                }
                #endif

                ZStack {
                    switch viewModel.state {
                    case .error:
                        viewModel.error.map(ErrorView.init)

                    case .initial:
                        if viewModel.canSearch {
                            if viewModel.isEmpty {
                                Text(L10n.noResults)
                            } else {
                                ContentGroupVStack(
                                    groups: viewModel.itemContentGroupViewModel.groups
                                )
                            }
                        } else {
                            suggestionsView
                        }

                    case .searching:
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity)
                .focusSection()
            }
        }
        #if os(tvOS)
        .ignoresSafeArea(edges: .horizontal)
        #endif
        .scrollIndicators(.hidden)
        .animation(.linear(duration: 0.2), value: viewModel.state)
        #if os(tvOS)
        .ignoresSafeArea(.keyboard)
        #endif
        .navigationTitle(L10n.search)
        .toolbarTitleDisplayMode(.inline)
        #if os(tvOS)
        .searchFocused($isSearchFocused)
        #endif
        .onReceive(tabItemSelected) { event in
            if event.isRepeat, event.isRoot {
                isSearchFocused = true
            }
        }
        .onFirstAppear {
            viewModel.getSuggestions()
        }
        .onChange(of: searchQuery) {
            viewModel.search(query: searchQuery)
        }
        #if os(iOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(L10n.search, text: $searchQuery)
                        .focused($isSearchFocused)
                        .submitLabel(.search)
                        .accessibilityIdentifier("library.search.field")
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(.thinMaterial, in: Capsule())

                Button {
                    isSearchFocused = false
                    tabCoordinator.selectedTabID = tabCoordinator.previousContentTabID ?? tabCoordinator.tabs.first?.item.id
                } label: {
                    Image(systemName: "xmark")
                        .frame(width: 44, height: 44)
                }
                .background(.thinMaterial, in: Circle())
                .accessibilityLabel(L10n.close)
                .accessibilityIdentifier("library.search.close")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .background(.background)
        }
        #else
        .searchable(
            text: $searchQuery,
            prompt: L10n.search
        )
        #endif
        .environmentObject(focusCoordinator)
        #if os(tvOS)
        .modifier(SearchSafeAreaModifier())
        .onReceive(viewModel.filterViewModel.$currentFilters) { filters in
            searchQuery = filters.query ?? ""
        }
        #endif
        #if os(iOS)
        .navigationBarFilterDrawer(
            viewModel: viewModel.filterViewModel,
            types: enabledDrawerFilters
        )
        #endif
    }
}
