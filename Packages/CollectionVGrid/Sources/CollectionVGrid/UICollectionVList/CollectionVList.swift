//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import SwiftUI

#if os(iOS)
/// An experimental iOS-only collection list.
public struct CollectionVList<
    Element,
    Data: Collection,
    ID: Hashable,
    Content: View
> where Data.Element == Element,
Data.Index == Int {

    let _id: KeyPath<Element, ID>
    let data: Data
    var deleteActionProvider: ((Element, CollectionVGridLocation) -> Void)?
    var deleteActionTitle: String
    var headerProvider: () -> any View
    var viewProvider: (Element, CollectionVGridLocation) -> Content

    init(
        id: KeyPath<Element, ID>,
        data: Data,
        deleteActionProvider: ((Element, CollectionVGridLocation) -> Void)? = nil,
        deleteActionTitle: String = "Delete",
        headerProvider: @escaping () -> any View,
        viewProvider: @escaping (Element, CollectionVGridLocation) -> Content
    ) {
        self._id = id
        self.data = data
        self.deleteActionProvider = deleteActionProvider
        self.deleteActionTitle = deleteActionTitle
        self.headerProvider = headerProvider
        self.viewProvider = viewProvider
    }
}

extension CollectionVList: UIViewRepresentable {
    public typealias UIViewType = UICollectionVList<Element, Data, ID, Content>

    public func makeUIView(context: Context) -> UIViewType {
        UICollectionVList(
            id: _id,
            data: data,
            deleteActionProvider: deleteActionProvider,
            deleteActionTitle: deleteActionTitle,
            headerProvider: headerProvider,
            viewProvider: viewProvider
        )
    }

    public func updateUIView(_ view: UIViewType, context: Context) {
        view.update(
            data: data,
            isScrollEnabled: context.environment.isScrollEnabled,
            verticalScrollIndicatorVisibility: context.environment.verticalScrollIndicatorVisibility
        )
    }
}
#endif
