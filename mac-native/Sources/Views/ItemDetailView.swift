import JellyfinAPI
import SwiftUI

struct ItemDetailView: View {

    struct Content {
        var item: BaseItemDto
        var seasons: [BaseItemDto] = []
        var episodes: [BaseItemDto] = []
        var nextUp: BaseItemDto?
        var similar: [BaseItemDto] = []
        var trailers: [BaseItemDto] = []
    }

    @Environment(\.library)
    private var library
    @Environment(PlayerModel.self)
    private var player
    @Environment(\.openURL)
    private var openURL

    let item: BaseItemDto

    @State
    private var loader = Loader<Content>()
    @State
    private var seasonID: String?

    var body: some View {
        LoadingView(loader: loader, retry: load) { content in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    hero(content)

                    if !content.seasons.isEmpty || !content.episodes.isEmpty {
                        episodes(content)
                    }

                    if let people = content.item.people, !people.isEmpty {
                        cast(people)
                    }

                    Shelf(title: "More Like This", items: content.similar, shape: .poster)
                }
                .padding(.bottom, 28)
            }
            .ignoresSafeArea(edges: .top)
        }
        // Opaque, so the screen underneath never shows through a pushed page.
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle(item.name ?? "")
        .toolbarTitleDisplayMode(.inline)
        .environment(\.refreshUserData) { Task { await load() } }
        .task(id: item.id) { await load() }
        .onChange(of: seasonID) { _, _ in Task { await loadEpisodes() } }
        .onChange(of: player.item == nil) { _, closed in
            if closed { Task { await load() } }
        }
    }

    // MARK: Loading

    private var seriesID: String? {
        switch item.type {
        case .series: item.id
        case .season, .episode: item.seriesID
        default: nil
        }
    }

    private func load() async {
        guard let library, let id = item.id else { return }

        await loader.load {
            var content = try await Content(item: library.item(id))

            if content.item.type == .series || content.item.type == .season, let seriesID {
                content.seasons = (try? await library.seasons(of: seriesID)) ?? []
                content.nextUp = try? await library.nextUp(seriesID: seriesID)
                // Open on the season being watched.
                let selected = seasonID
                    ?? (content.item.type == .season ? content.item.id : nil)
                    ?? content.nextUp?.seasonID
                    ?? content.seasons.first(where: { ($0.userData?.unplayedItemCount ?? 0) > 0 })?.id
                    ?? content.seasons.first?.id
                seasonID = selected
                content.episodes = (try? await library.episodes(of: seriesID, seasonID: selected)) ?? []
            }

            if content.item.type == .movie || content.item.type == .series {
                content.similar = (try? await library.similar(to: id)) ?? []
            }
            if (content.item.localTrailerCount ?? 0) > 0 {
                content.trailers = await library.localTrailers(of: id)
            }
            return content
        }
    }

    private func loadEpisodes() async {
        guard let library, let seriesID, let seasonID, loader.value != nil else { return }
        guard let episodes = try? await library.episodes(of: seriesID, seasonID: seasonID) else { return }
        loader.update { $0.episodes = episodes }
    }

    // MARK: Hero

    private func hero(_ content: Content) -> some View {
        let item = content.item
        let target = item.isPlayable ? item : (content.nextUp ?? content.episodes.first)

        return ZStack(alignment: .bottomLeading) {
            Artwork(url: library?.backdropURL(for: item) ?? library?.landscapeURL(for: item, width: 1920))
                .frame(maxWidth: .infinity)
                .frame(height: 520)
                .clipped()
                .backgroundExtensionEffect()
                .overlay {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.35),
                            .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.85), location: 0.85),
                            .init(color: Color(nsColor: .windowBackgroundColor), location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                }

            VStack(alignment: .leading, spacing: 12) {
                if item.type == .episode, let series = item.seriesName {
                    Text(series).font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text(item.name ?? "")
                    .font(.system(size: 40, weight: .bold))
                    .lineLimit(2)

                metadata(item)

                HStack(spacing: 10) {
                    if let target {
                        Button {
                            guard let library else { return }
                            player.play(target, library: library, queue: queue(after: target, in: content))
                        } label: {
                            Label(playTitle(for: target, isSeries: !item.isPlayable), systemImage: "play.fill")
                                .padding(.horizontal, 8)
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.extraLarge)
                        .keyboardShortcut(.defaultAction)

                        if target.resumePosition != nil {
                            Button("Start Over", systemImage: "arrow.counterclockwise") {
                                guard let library else { return }
                                player.play(target, library: library, queue: queue(after: target, in: content), fromBeginning: true)
                            }
                            .buttonStyle(.glass)
                            .controlSize(.extraLarge)
                        }
                    }

                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button(item.isPlayed ? "Mark as Unplayed" : "Mark as Played", systemImage: item.isPlayed ? "checkmark.circle.fill" : "checkmark.circle") {
                                toggle { try await $0.setPlayed(!item.isPlayed, itemID: $1) }
                            }
                            Button(item.isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: item.isFavorite ? "heart.fill" : "heart") {
                                toggle { try await $0.setFavorite(!item.isFavorite, itemID: $1) }
                            }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.extraLarge)
                    }

                    DownloadButton(item: item)
                        .buttonStyle(.glass)
                        .controlSize(.extraLarge)

                    if let trailer = content.trailers.first {
                        Button("Trailer", systemImage: "movieclapper") {
                            guard let library else { return }
                            player.play(trailer, library: library, queue: Array(content.trailers.dropFirst()), fromBeginning: true)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.extraLarge)
                    } else if let link = item.remoteTrailers?.first?.url, let url = URL(string: link) {
                        Button("Trailer", systemImage: "movieclapper") { openURL(url) }
                            .buttonStyle(.glass)
                            .controlSize(.extraLarge)
                            .help("Opens the trailer in your browser")
                    }
                }
                .padding(.top, 4)

                if let tagline = item.taglines?.first {
                    Text(tagline).font(.headline)
                }
                if let overview = item.overview {
                    Text(overview)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(5)
                        .frame(maxWidth: 720, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 8)
        }
    }

    private func metadata(_ item: BaseItemDto) -> some View {
        let parts: [String] = [
            item.episodeLabel,
            item.productionYear.map(String.init),
            item.runtimeLabel,
            item.officialRating,
            item.communityRating.map { String(format: "★ %.1f", $0) },
            item.genres?.prefix(3).joined(separator: ", "),
        ].compactMap(\.self).filter { !$0.isEmpty }

        return Text(parts.joined(separator: "  ·  "))
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)
    }

    private func playTitle(for target: BaseItemDto, isSeries: Bool) -> String {
        let verb = target.resumePosition != nil ? "Resume" : "Play"
        if isSeries, let label = target.episodeLabel { return "\(verb) \(label)" }
        if let remaining = target.remainingLabel { return "\(verb) · \(remaining)" }
        return verb
    }

    private func queue(after target: BaseItemDto, in content: Content) -> [BaseItemDto] {
        guard let index = content.episodes.firstIndex(where: { $0.id == target.id }) else { return [] }
        return Array(content.episodes.dropFirst(index + 1))
    }

    private func toggle(_ change: @escaping (Library, String) async throws -> Void) {
        guard let library, let id = item.id else { return }
        Task {
            try? await change(library, id)
            await load()
        }
    }

    // MARK: Episodes

    private func episodes(_ content: Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Episodes").font(.title3.weight(.semibold))
                Spacer()
                if let season = content.seasons.first(where: { $0.id == seasonID }) {
                    DownloadButton(item: season)
                        .id(season.id)
                        .buttonStyle(.glass)
                }
                if content.seasons.count > 1 {
                    Picker("Season", selection: $seasonID) {
                        ForEach(content.seasons, id: \.id) { season in
                            Text(season.name ?? "Season").tag(season.id)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }

            LazyVStack(spacing: 4) {
                ForEach(content.episodes, id: \.id) { episode in
                    EpisodeRow(episode: episode) {
                        guard let library else { return }
                        player.play(episode, library: library, queue: queue(after: episode, in: content))
                    }
                    .contextMenu {
                        DownloadButton(item: episode)
                    }
                }
            }
        }
        .padding(.horizontal, 28)
    }

    // MARK: Cast

    private func cast(_ people: [BaseItemPerson]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Cast & Crew").font(.title3.weight(.semibold)).padding(.horizontal, 28)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(Array(people.prefix(24).enumerated()), id: \.offset) { _, person in
                        VStack(spacing: 6) {
                            Artwork(
                                url: person.id.flatMap { library?.imageURL(itemID: $0, kind: .primary, tag: person.primaryImageTag, maxWidth: 240) },
                                systemImage: "person.fill"
                            )
                            .frame(width: 96, height: 96)
                            .clipShape(.circle)

                            Text(person.name ?? "").font(.callout.weight(.medium)).lineLimit(1)
                            if let role = person.role, !role.isEmpty {
                                Text(role).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .frame(width: 112)
                    }
                }
                .padding(.horizontal, 28)
            }
            .scrollIndicators(.never)
        }
    }
}

private struct EpisodeRow: View {

    @Environment(\.library)
    private var library

    let episode: BaseItemDto
    let play: () -> Void

    @State
    private var hovered = false

    var body: some View {
        Button(action: play) {
            HStack(alignment: .top, spacing: 16) {
                ItemCard(item: episode, shape: .landscape, width: 200, showsTitle: false)
                    .overlay {
                        if hovered {
                            Image(systemName: "play.fill")
                                .font(.title2)
                                .padding(14)
                                .glassEffect(.regular, in: .circle)
                        }
                    }

                VStack(alignment: .leading, spacing: 4) {
                    Text([episode.indexNumber.map { "\($0)." }, episode.name].compactMap(\.self).joined(separator: " "))
                        .font(.headline)
                    HStack(spacing: 6) {
                        Text([episode.runtimeLabel, episode.remainingLabel].compactMap(\.self).joined(separator: " · "))
                        if let status = DownloadManager.shared.record(for: episode.id)?.status {
                            Image(systemName: status == .done ? "arrow.down.circle.fill" : "arrow.down.circle.dotted")
                                .help(status == .done ? "Available offline" : "Downloading")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if let overview = episode.overview {
                        Text(overview)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                }
                .padding(.top, 4)

                Spacer(minLength: 0)
            }
            .padding(10)
            .background(hovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
