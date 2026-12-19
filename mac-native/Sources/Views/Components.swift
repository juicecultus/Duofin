import JellyfinAPI
import Network
import NukeUI
import Observation
import SwiftUI

// MARK: Reachability

/// Publishes whether the Mac currently has a usable network path.
@MainActor
@Observable
final class Reachability {

    private(set) var isOnline = true
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.isOnline = online }
        }
        monitor.start(queue: .global(qos: .utility))
    }
}

// MARK: Loading

/// Loads a value, keeps the last good one during refreshes, and exposes failures.
@MainActor
@Observable
final class Loader<Value> {

    enum Phase {
        case loading
        case loaded(Value)
        case failed(Error)
    }

    private(set) var phase: Phase = .loading
    private(set) var loadedAt: Date?
    private var generation = 0

    var value: Value? {
        if case let .loaded(value) = phase { return value }
        return nil
    }

    var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    /// Runs `operation`. A refresh of loaded content keeps showing it and ignores failures.
    func load(_ operation: () async throws -> Value) async {
        generation += 1
        let current = generation
        if value == nil { phase = .loading }

        do {
            let result = try await operation()
            guard current == generation else { return }
            phase = .loaded(result)
            loadedAt = .now
        } catch is CancellationError {
        } catch {
            guard current == generation, value == nil else { return }
            phase = .failed(error)
        }
    }

    func update(_ transform: (inout Value) -> Void) {
        guard case var .loaded(value) = phase else { return }
        transform(&value)
        phase = .loaded(value)
    }
}

/// Shows a loader's spinner, error or content. A failed load retries by itself
/// when the network comes back.
struct LoadingView<Value, Content: View>: View {

    @Environment(Reachability.self)
    private var reachability

    let loader: Loader<Value>
    let retry: () async -> Void
    @ViewBuilder
    let content: (Value) -> Content

    var body: some View {
        Group {
            switch loader.phase {
            case .loading:
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .loaded(value):
                content(value)
            case let .failed(error):
                ContentUnavailableView {
                    Label(reachability.isOnline ? "Couldn't Load" : "You're Offline", systemImage: reachability.isOnline ? "exclamationmark.triangle" : "wifi.slash")
                } description: {
                    Text(error.localizedDescription)
                } actions: {
                    Button("Try Again") { Task { await retry() } }
                        .buttonStyle(.glassProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: reachability.isOnline) { _, online in
            guard online, loader.isFailed else { return }
            Task {
                // Let DHCP and DNS settle before the request.
                try? await Task.sleep(for: .seconds(2))
                await retry()
            }
        }
    }
}

// MARK: Artwork

struct Artwork: View {

    let url: URL?
    var systemImage = "film"

    var body: some View {
        LazyImage(url: url) { state in
            if let image = state.image {
                image.resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: systemImage)
                        .font(.title)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}

// MARK: Cards

enum CardShape {
    case poster
    case landscape

    var ratio: CGFloat { self == .poster ? 2.0 / 3.0 : 16.0 / 9.0 }
}

struct ItemCard: View {

    @Environment(\.library)
    private var library

    let item: BaseItemDto
    let shape: CardShape
    var width: CGFloat?
    var showsTitle = true

    @AppStorage(Prefs.showProgress)
    private var showProgress = true
    @AppStorage(Prefs.showBadges)
    private var showBadges = true

    @State
    private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(shape.ratio, contentMode: .fit)
                .overlay {
                    Artwork(
                        url: shape == .poster ? library?.posterURL(for: item) : library?.landscapeURL(for: item),
                        systemImage: item.type == .episode || item.type == .series ? "tv" : "film"
                    )
                }
                .overlay(alignment: .topTrailing) { badge }
                .overlay(alignment: .topLeading) {
                    if showBadges, item.is4K || (item.type == .series && FourKIndex.shared.seriesIDs.contains(item.id ?? "")) {
                        Text("4K")
                            .font(.caption2.weight(.heavy))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.7), in: .rect(cornerRadius: 4))
                            .foregroundStyle(.white)
                            .padding(6)
                            .accessibilityLabel("4K")
                    }
                }
                .overlay(alignment: .bottom) { progress }
                .clipShape(.rect(cornerRadius: 10))
                .shadow(color: .black.opacity(hovered ? 0.35 : 0.15), radius: hovered ? 12 : 4, y: hovered ? 6 : 2)
                .scaleEffect(hovered ? 1.03 : 1)

            if showsTitle {
              VStack(alignment: .leading, spacing: 1) {
                Text(item.cardTitle)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                if let subtitle = shape == .landscape ? (item.cardSubtitle ?? item.remainingLabel) : item.cardSubtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
              }
            }
        }
        .frame(width: width)
        .contentShape(.rect)
        .onHover { hovered = $0 }
        .animation(.snappy(duration: 0.18), value: hovered)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([item.cardTitle, item.cardSubtitle].compactMap(\.self).joined(separator: ", "))
    }

    @ViewBuilder
    private var badge: some View {
        if !showBadges {
            EmptyView()
        } else if item.isPlayed {
            Image(systemName: "checkmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .tint)
                .font(.title3)
                .padding(6)
        } else if let count = item.userData?.unplayedItemCount, count > 0 {
            Text(count, format: .number)
                .font(.caption.weight(.bold).monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.tint, in: .capsule)
                .foregroundStyle(.white)
                .padding(6)
        }
    }

    @ViewBuilder
    private var progress: some View {
        if showProgress, let progress = item.progress {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.black.opacity(0.45))
                    Rectangle().fill(.tint).frame(width: proxy.size.width * progress)
                }
            }
            .frame(height: 4)
        }
    }
}

/// A titled, horizontally scrolling shelf of cards.
struct Shelf: View {

    let title: String
    let items: [BaseItemDto]
    let shape: CardShape
    var seeAll: Route?

    @AppStorage(Prefs.posterSize)
    private var posterSize = Prefs.PosterSize.medium

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    if let seeAll {
                        NavigationLink(value: seeAll) {
                            HStack(spacing: 4) {
                                Text(title).font(.title3.weight(.semibold))
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(title).font(.title3.weight(.semibold))
                    }
                    Spacer()
                }
                .padding(.horizontal, 24)

                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(items, id: \.id) { item in
                            ItemLink(item: item) {
                                ItemCard(item: item, shape: shape, width: shape == .poster ? posterSize.shelfPoster : posterSize.shelfLandscape)
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)
                }
                .scrollIndicators(.never)
                .scrollClipDisabled()
            }
        }
    }
}

/// Opens an item's page, with the standard context menu.
struct ItemLink<Label: View>: View {

    @Environment(\.library)
    private var library
    @Environment(PlayerModel.self)
    private var player
    @Environment(\.refreshUserData)
    private var refreshUserData
    @Environment(\.openWindow)
    private var openWindow

    let item: BaseItemDto
    @ViewBuilder
    let label: () -> Label

    var body: some View {
        NavigationLink(value: Route.forItem(item), label: label)
            .buttonStyle(.plain)
            .contextMenu {
                if item.isPlayable {
                    Button("Play", systemImage: "play.fill") {
                        guard let library else { return }
                        player.play(item, library: library)
                    }
                    if item.resumePosition != nil {
                        Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                            guard let library else { return }
                            player.play(item, library: library, fromBeginning: true)
                        }
                    }
                    Divider()
                }
                Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                    openWindow(id: "item", value: item.id ?? "")
                }
                DownloadButton(item: item)
                Divider()
                Button(item.isPlayed ? "Mark as Unplayed" : "Mark as Played", systemImage: item.isPlayed ? "circle" : "checkmark.circle") {
                    update { try await $0.setPlayed(!item.isPlayed, itemID: $1) }
                }
                Button(item.isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: item.isFavorite ? "heart.slash" : "heart") {
                    update { try await $0.setFavorite(!item.isFavorite, itemID: $1) }
                }
            }
    }

    private func update(_ change: @escaping (Library, String) async throws -> Void) {
        guard let library, let id = item.id else { return }
        Task {
            try? await change(library, id)
            refreshUserData()
        }
    }
}

private struct RefreshUserDataKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    /// Asks the enclosing screen to reload after watched or favorite state changed.
    var refreshUserData: () -> Void {
        get { self[RefreshUserDataKey.self] }
        set { self[RefreshUserDataKey.self] = newValue }
    }
}
