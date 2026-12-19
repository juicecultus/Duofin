//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import Defaults
import FactoryKit
import JellyfinAPI
import SwiftUI

/// The series the server counts as 4K.
///
/// A series has no resolution of its own; the server decides from its episodes.
/// That answer only comes from a filtered query, so it is fetched once and kept
/// here for the poster badge.
@MainActor
final class FourKSeriesIndex: ObservableObject {

    static let shared = FourKSeriesIndex()

    @Published
    private(set) var ids: Set<String> = []

    private var loadedFor: String?
    private var loadedAt: Date?

    func refreshIfNeeded() {
        guard let session = Container.shared.currentUserSession() else { return }

        if loadedFor == session.user.id, let loadedAt, Date().timeIntervalSince(loadedAt) < 600 { return }
        loadedFor = session.user.id
        loadedAt = Date()

        Task {
            var parameters = Paths.GetItemsParameters()
            parameters.userID = session.user.id
            parameters.isRecursive = true
            parameters.includeItemTypes = [.series]
            parameters.isIs4K = true
            parameters.limit = 2000
            parameters.enableUserData = false
            if let items = try? await session.client.send(Paths.getItems(parameters: parameters)).value.items {
                ids = Set(items.compactMap(\.id))
            }
        }
    }
}

struct PosterIndicatorsOverlay: View {

    @ObservedObject
    private var fourKSeries = FourKSeriesIndex.shared

    @Default(.accentColor)
    private var accentColor

    @Environment(\.isSelected)
    private var isSelected
    @Environment(\.posterConfiguration)
    private var posterConfiguration

    @ViewContextContains(.isInResume)
    private var isInResume

    @SharedBaseItem
    var item: BaseItemDto
    let posterDisplayType: PosterDisplayType

    private var indicators: PosterIndicator {
        posterConfiguration.indicators
    }

    private var indicatorSize: CGFloat {
        UIDevice.isTV ? 45 : 25
    }

    private var showsUnplayedIndicator: Bool {
        indicators.contains(.unplayed) &&
            item.canBePlayed &&
            !item.isLiveStream &&
            item.userData?.isPlayed == false &&
            (item.userData?.playbackPositionTicks ?? 0) == 0
    }

    /// Ultra HD video, including wide 2.39:1 encodes.
    private var is4K: Bool {
        let video = item.mediaStreams?.first { $0.type == .video }
        let width = item.width ?? video?.width ?? 0
        let height = item.height ?? video?.height ?? 0
        if width >= 3800 || height >= 2100 { return true }
        if item.type == .series, let id = item.id, fourKSeries.ids.contains(id) { return true }
        // A series has no resolution of its own, so it counts when it carries a 4K tag.
        return item.tags?.contains { $0.localizedCaseInsensitiveContains("4K") } ?? false
    }

    private var showsProgressIndicator: Bool {
        indicators.contains(.progress) &&
            item.progressLabel != nil
    }

    private var showsFavoriteIndicator: Bool {
        indicators.contains(.favorited) && item.userData?.isFavorite == true
    }

    private var showsPlayedIndicator: Bool {
        indicators.contains(.played) &&
            item.canBePlayed &&
            !item.isLiveStream &&
            item.userData?.isPlayed == true &&
            !isInResume &&
            (item.userData?.playbackPositionTicks ?? 0) == 0
    }

    @ArrayBuilder<QuadrantItem>
    private var bottomIndicators: [QuadrantItem] {
        if item.isRecording {
            QuadrantItem(color: .red) {
                Text(Image(systemName: "record.circle"))
                    .accessibilityLabel(L10n.recording)
            }
        }

        if showsFavoriteIndicator {
            QuadrantItem(color: .pink) {
                Text(Image(systemName: "heart.fill"))
                    .accessibilityLabel(L10n.favorited)
            }
        }

        if showsPlayedIndicator {
            QuadrantItem(color: accentColor) {
                Text(Image(systemName: "checkmark"))
                    .fontWeight(.bold)
                    .accessibilityLabel(L10n.played)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if showsUnplayedIndicator {
                    UnplayedIndicator(
                        count: posterConfiguration.unplayedStyle == .count ? item.userData?.unplayedItemCount : nil
                    )
                    .frame(height: indicatorSize)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }

                if is4K {
                    Text("4K")
                        .font(.caption2.weight(.heavy))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.white)
                        .padding(UIDevice.isTV ? 10 : 5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .accessibilityLabel("4K")
                }

                if !showsProgressIndicator {
                    Quadrant(.bottomTrailing) {
                        bottomIndicators
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if showsProgressIndicator {
                ProgressIndicator(
                    title: item.progressLabel ?? "",
                    progress: item.progressPercentage ?? 0,
                    posterDisplayType: posterDisplayType
                ) {
                    bottomIndicators
                }
            }
        }
        .opacity(isSelected ? 0.85 : 1)
        .onAppear { fourKSeries.refreshIfNeeded() }
        .posterCornerRadius(posterDisplayType)
    }
}

struct PosterSelectionOverlay: View {

    @Default(.accentColor)
    private var accentColor

    @Environment(\.isSelected)
    private var isSelected

    var body: some View {
        if isSelected {
            ContainerRelativeShape()
                .stroke(accentColor, lineWidth: UIDevice.isTV ? 12 : 8)
                .clipped()
                .accessibilityHidden(true)
        }
    }
}
