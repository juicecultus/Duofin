//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import CollectionVGrid
import Defaults
import FactoryKit
import JellyfinAPI
import SwiftUI
@_spi(Advanced) import SwiftUIIntrospect

struct PagingLibraryView<Library: PagingLibrary>: View where Library.Element: LibraryElement {

    private enum Focus: String {

        case firstElement = "pagingLibrary-firstElement"
    }

    typealias Element = Library.Element

    @Environment(\.layoutDirection)
    private var layoutDirection

    @Environment(\.duoGeometry)
    private var duoGeometry

    @Default(.Customization.Library.rememberLayout)
    private var rememberIndividualLibraryStyle
    @Default(.Customization.Library.style)
    private var defaultLibraryStyle

    @Environment(\.tabSafeAreaInsets)
    private var tabSafeAreaInsets

    @Environment(\.dynamicTypeSize)
    private var dynamicTypeSize
    @Environment(\.horizontalSizeClass)
    private var horizontalSizeClass

    @Namespace
    private var namespace

    @Router
    private var router

    @State
    private var isSafeAreaBarApplied: Bool = false

    @StateObject
    private var focusCoordinator = FocusCoordinator(waitingFor: Focus.firstElement.rawValue)
    @StateObject
    private var gridProxy = CollectionVGridProxy()
    @StateObject
    private var viewModel: PagingLibraryViewModel<Library>

    @StoredValue
    private var parentLibraryStyle: LibraryStyle

    @TabItemSelected
    private var tabItemSelected

    private let displayTitle: String?

    private var libraryStyleOptions: LibraryStyleOptions {
        viewModel.libraryStyleOptions
    }

    private var libraryStyle: LibraryStyle {
        libraryStyleOptions.normalized(storedLibraryStyle)
    }

    private var isLibraryStyleSectionVisible: Bool {
        libraryStyleOptions.hasVisibleControls ||
            (
                libraryStyle.displayType == .list &&
                    horizontalSizeClass == .regular &&
                    libraryStyleOptions.displayTypes.contains(.list)
            )
    }

    private var storedLibraryStyle: LibraryStyle {
        rememberIndividualLibraryStyle ? parentLibraryStyle : defaultLibraryStyle
    }

    private var storedLibraryStyleBinding: Binding<LibraryStyle> {
        rememberIndividualLibraryStyle ? $parentLibraryStyle : $defaultLibraryStyle
    }

    init(library: Library, displayTitle: String? = nil) {
        self.displayTitle = displayTitle
        self._parentLibraryStyle = StoredValue(.User.libraryStyle(id: library.parent.pagingLibraryID))
        self._viewModel = StateObject(wrappedValue: PagingLibraryViewModel(library: library))
    }

    private func contentInsets(for frame: FrameAndSafeAreaInsets) -> EdgeInsets {
        #if os(tvOS)
        // The collection disables automatic adjustment, so include both the local
        // safe area (including filter bars) and the tab's measured top inset.
        var insets = frame.safeAreaInsets
        insets.top = max(insets.top, tabSafeAreaInsets.top)

        return insets + EdgeInsets.itemSpacing
        #else
        var insets: EdgeInsets = if isSafeAreaBarApplied {
            frame.safeAreaInsets + EdgeInsets.itemSpacing
        } else {
            EdgeInsets(
                top: 0,
                leading: frame.safeAreaInsets.leading,
                bottom: 0,
                trailing: frame.safeAreaInsets.trailing
            ) + EdgeInsets.itemSpacing
        }

        // TODO: shouldn't need explicitly for list, find fix
        if libraryStyle.displayType == .list {
            insets.leading = frame.safeAreaInsets.leading
            insets.trailing = frame.safeAreaInsets.trailing
        }

        let left = duoGeometry.safeArea.left + EdgeInsets.itemSpacing
        let right = duoGeometry.safeArea.right + EdgeInsets.itemSpacing
        insets.leading = max(insets.leading, layoutDirection == .leftToRight ? left : right)
        insets.trailing = max(insets.trailing, layoutDirection == .leftToRight ? right : left)
        return insets
        #endif
    }

    private var elementsView: some View {
        AlternateLayoutView {
            Color.clear
        } content: { frame in

            CollectionVGrid(
                uniqueElements: viewModel.displayedElements,
                layout: Element.layout(
                    for: libraryStyle,
                    options: libraryStyleOptions,
                    insets: contentInsets(for: frame),
                    availableWidth: frame.frame.width,
                    accessibility: dynamicTypeSize.isAccessibilitySize
                )
            ) { element in
                element.makeBody(libraryStyle: libraryStyle)
                    #if os(tvOS)
                        .if(element.id == viewModel.displayedElements.first?.id) { view in
                            view
                                .coordinatedFocus(Focus.firstElement.rawValue)
                                .environmentObject(focusCoordinator)
                        }
                        .introspect(.viewController, on: .tvOS(.v26...)) { controller in
                            // Do not have hosting controller apply safe regions
                            // TODO: do in CollectionVGrid instead
                            if let hostingController = controller as? UIHostingController<AnyView> {
                                hostingController.safeAreaRegions.remove(.container)
                            }
                        }
                    #endif
            }
            .onReachedBottomEdge(offset: .offset(300)) {
                if viewModel.isSearchActive {
                    viewModel.getNextSearchPage()
                } else {
                    viewModel.getNextPage()
                }
            }
            .proxy(gridProxy)
            .onRefresh {
                await viewModel.background.refresh()
            }
            #if os(tvOS)
            .introspect(.scrollView, on: .tvOS(.v26...)) { collectionView in
                // TODO: CollectionVGrid option instead
                collectionView.contentInsetAdjustmentBehavior = .never
            }
            #endif
            .ignoresSafeArea()
        }
        .scrollIndicators(.hidden)
        .withViewContext(.isListRowSeparatorVisible)
        .withViewContext(.isThumb)
        .onReceive(tabItemSelected) { event in
            if event.isRepeat, event.isRoot {
                gridProxy.scrollToTop(animated: true)
            }
        }
    }

    @ViewBuilder
    private var menuContent: some View {
        if isLibraryStyleSectionVisible {
            LibraryStyleSection(
                libraryStyle: storedLibraryStyleBinding,
                options: libraryStyleOptions
            )
        }

        viewModel.library.makeMenuContent(environment: $viewModel.environment)

        if let parent = viewModel.library.parent as? BaseItemDto {
            ShuffleButton(item: parent)
        }

        Button(L10n.random, systemImage: "dice.fill") {
            viewModel.getRandomItem()
        }
    }

    var body: some View {
        viewModel.library.makeLibraryBody(viewModel: viewModel) {
            ZStack {
                switch viewModel.state {
                case .initial, .refreshing:
                    ProgressView()
                        .duoCenteredState()
                        #if os(tvOS)
                        .coordinatedFocus(.placeholder)
                        #endif

                case .content:
                    if viewModel.isSearchActive, viewModel.background.is(.searching) {
                        ProgressView()
                            .duoCenteredState()
                    } else if viewModel.displayedElements.isEmpty {
                        ContentUnavailableView(
                            viewModel.isSearchActive ? L10n.noResults.localizedCapitalized : L10n.noItems.localizedCapitalized,
                            systemImage: viewModel.isSearchActive ? "magnifyingglass" : "rectangle.on.rectangle.slash"
                        )
                        .duoCenteredState()
                        .focusable()
                        #if os(tvOS)
                        .coordinatedFocus(.fallback)
                        #endif
                    } else {
                        elementsView
                    }

                case .error:
                    viewModel.error.map(ErrorView.init)
                        #if os(tvOS)
                            .coordinatedFocus(.fallback)
                        #endif
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(.linear(duration: 0.2), value: viewModel.background.is(.searching))
        .navigationTitle(displayTitle ?? viewModel.library.parent.displayTitle)
        #if os(iOS)
        .modifier(LibraryTotalsSubtitle(parent: viewModel.library.parent as? BaseItemDto))
        #endif
        .errorMessage($viewModel.error)
        .onPreferenceChange(IsSafeAreaBarApplied.self) { newValue in
            isSafeAreaBarApplied = newValue
        }
        #if os(iOS)
        .toolbarTitleDisplayMode(router.isRootOfPath ? .inlineLarge : .inline)
        #endif
        .onChange(of: viewModel.environment) {
            viewModel.refreshForEnvironmentChange()
        }
        .onChange(of: libraryStyle) { oldStyle, newStyle in
            if Element.layout(for: oldStyle, options: libraryStyleOptions, insets: .zero) ==
                Element.layout(for: newStyle, options: libraryStyleOptions, insets: .zero)
            {
                gridProxy.redraw()
            }
        }
        .onReceive(viewModel.events) { event in
            switch event {
            case let .gotRandomItem(element):
                element.libraryDidSelectElement(router: router, in: namespace)
            }
        }
        .onFirstAppear {
            viewModel.refresh()
        }
        #if os(tvOS)
        .environmentObject(focusCoordinator)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if let parent = viewModel.library.parent as? BaseItemDto {
                    ShuffleButton(item: parent)
                }
            }
        }
        #else
        .navigationBarMenuButton(
            isLoading: viewModel.background.is(.gettingNextPage) || viewModel.background.is(.gettingNextSearchPage)
        ) {
            menuContent
        }
        #endif
    }
}

#if os(iOS)
/// Shows "781 movies · 54 played · 727 unplayed" under a movie or show library's title.
///
/// The server groups movies into collections when browsing but not when filtering
/// by watched state, so a browsing total and the played and unplayed totals
/// disagree. Counting with collections expanded makes the three add up, while
/// the grid keeps showing collections.
private struct LibraryTotalsSubtitle: ViewModifier {

    let parent: BaseItemDto?

    @State
    private var text = ""

    private var countedType: BaseItemKind? {
        switch parent?.collectionType {
        case .movies: .movie
        case .tvshows: .series
        default: nil
        }
    }

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26, *) {
                content.navigationSubtitle(text)
            } else {
                content
            }
        }
        .task(id: parent?.id) { await load() }
    }

    private func load() async {
        guard let type = countedType, let id = parent?.id,
              let session = Container.shared.currentUserSession()
        else {
            text = ""
            return
        }

        func count(played: Bool?) async throws -> Int {
            var parameters = Paths.GetItemsParameters()
            parameters.userID = session.user.id
            parameters.parentID = id
            parameters.isRecursive = true
            parameters.includeItemTypes = [type]
            parameters.isPlayed = played
            parameters.isCollapseBoxSetItems = false
            parameters.limit = 0
            parameters.enableTotalRecordCount = true
            return try await session.client.send(Paths.getItems(parameters: parameters)).value.totalRecordCount ?? 0
        }

        guard let total = try? await count(played: nil), let played = try? await count(played: true) else { return }

        let noun = type == .series ? "shows" : "movies"
        text = "\(total) \(noun) · \(played) played · \(max(0, total - played)) unplayed"
    }
}
#endif
