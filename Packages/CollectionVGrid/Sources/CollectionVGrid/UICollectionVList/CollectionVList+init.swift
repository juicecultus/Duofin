//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import SwiftUI

// MARK: Collection

#if os(iOS)
public extension CollectionVList {

    init(
        uniqueElements: Data,
        id: KeyPath<Element, ID>,
        @ViewBuilder header: @escaping () -> any View,
        @ViewBuilder content: @escaping (Element) -> Content
    ) {
        self.init(
            id: id,
            data: uniqueElements,
            headerProvider: header,
            viewProvider: { e, _ in content(e) }
        )
    }
}

public extension CollectionVList where Element: Identifiable, ID == Element.ID {

    init(
        uniqueElements: Data,
        @ViewBuilder header: @escaping () -> any View,
        @ViewBuilder content: @escaping (Element) -> Content
    ) {
        self.init(
            id: \.id,
            data: uniqueElements,
            headerProvider: header,
            viewProvider: { e, _ in content(e) }
        )
    }
}
#endif
