//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import SwiftUI

#if os(iOS)
public extension CollectionVList {

    func onRowDelete(title: String = "Delete", perform action: @escaping (Element) -> Void) -> Self {
        copy(modifying: \.deleteActionProvider, to: { e, _ in action(e) })
            .copy(modifying: \.deleteActionTitle, to: title)
    }

    func onRowDelete(title: String = "Delete", perform action: @escaping (Element, CollectionVGridLocation) -> Void) -> Self {
        copy(modifying: \.deleteActionProvider, to: action)
            .copy(modifying: \.deleteActionTitle, to: title)
    }
}
#endif
