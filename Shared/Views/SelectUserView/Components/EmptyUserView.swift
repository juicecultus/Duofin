//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import SwiftUI

extension SelectUserView {

    struct EmptyUserView: View {

        let action: () -> Void

        @Environment(\.dynamicTypeSize)
        private var dynamicTypeSize

        private func columns(for width: CGFloat) -> CGFloat {
            #if os(tvOS)
            5
            #else
            CGFloat(DuoLayoutMetrics.columns(
                width: max(0, width - 2 * DuoLayoutMetrics.gutter),
                minimumWidth: 160,
                accessibility: dynamicTypeSize.isAccessibilitySize
            ))
            #endif
        }

        private var imageView: some View {
            RelativeSystemImageView(systemName: "plus")
                .foregroundStyle(Color.secondary)
                .aspectRatio(1, contentMode: .fit)
                .backport
                .glassEffect(in: .circle)
        }

        private var addUserButton: some View {
            Button(action: action) {
                #if os(tvOS)
                imageView
                    .hoverEffect(.highlight)

                Text(L10n.addUser)
                    .font(.headline)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                #else
                VStack {
                    imageView

                    Text(L10n.addUser)
                        .font(.headline)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                }
                #endif
            }
            .foregroundStyle(.primary, .secondary)
            .buttonBorderShape(.circle)
            #if os(tvOS)
            .buttonStyle(.borderless)
            .coordinatedFocus(Focus.focusedUserButton.rawValue)
            #endif
        }

        var body: some View {
            GeometryReader { geometry in
                let columns = columns(for: geometry.size.width)
                addUserButton
                    .frame(maxWidth: min(
                        UIDevice.isTV ? .infinity : 160,
                        (geometry.size.width - EdgeInsets.edgePadding * (columns + 1)) / columns
                    ))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .focusSection()
            }
        }
    }
}
