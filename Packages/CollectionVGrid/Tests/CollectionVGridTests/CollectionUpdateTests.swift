//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

#if canImport(UIKit)
@testable import CollectionVGrid
import SwiftUI
import Testing

@Suite(.serialized)
@MainActor
struct CollectionVGridUpdateTests {
    @Test
    func `colliding I ds slices and staged updates keep the correct elements`() async throws {
        var configured: [Int] = []
        let values = (0 ..< 8).map(CollidingID.init)
        let view = UICollectionVGrid(
            id: \.self, data: values[2 ..< 6], layout: .columns(2),
            onReachedBottomEdge: {}, onReachedBottomEdgeOffset: .offset(0),
            onReachedTopEdge: {}, onReachedTopEdgeOffset: .offset(0), proxy: nil
        ) { element, _ in
            configured.append(element.value)
            return Text("\(element.value)").frame(height: 40)
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(view)
        view.frame = window.bounds
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        view.update(data: values[2 ..< 6], layout: .columns(2), isScrollEnabled: true, verticalScrollIndicatorVisibility: .automatic)
        view.layoutIfNeeded()
        let next = [CollidingID(value: 5), CollidingID(value: 3), CollidingID(value: 7)]
        view.update(data: next[...], layout: .columns(2), isScrollEnabled: true, verticalScrollIndicatorVisibility: .automatic)
        try await Task.sleep(for: .milliseconds(150))
        let collection = try #require(view.subviews.compactMap { $0 as? UICollectionView }.first)
        #expect(collection.numberOfItems(inSection: 0) == 3)
        configured.removeAll()
        view.update(data: next[...], layout: .columns(2), isScrollEnabled: true, verticalScrollIndicatorVisibility: .automatic)
        #expect(!configured.isEmpty)
        #expect(Set(configured).isSubset(of: Set(next.map(\.value))))

        view.update(data: [], layout: .columns(2), isScrollEnabled: true, verticalScrollIndicatorVisibility: .automatic)
        #expect(collection.numberOfItems(inSection: 0) == 0)
    }

    @Test
    func `changing navigation insets keeps the visible cell and layer`() throws {
        let items = Array(0 ..< 80)
        func layout(_ top: CGFloat) -> CollectionVGridLayout {
            .columns(2, insets: .init(top: top, leading: 10, bottom: 10, trailing: 10))
        }

        let grid = SnapshotCountingGrid(
            id: \.self, data: items, layout: layout(108),
            onReachedBottomEdge: {}, onReachedBottomEdgeOffset: .offset(0),
            onReachedTopEdge: {}, onReachedTopEdgeOffset: .offset(0), proxy: nil
        ) { item, _ in Text(String(item)) }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 382, height: 678))
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(grid)
        grid.frame = window.bounds
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        grid.update(data: items, layout: layout(108), isScrollEnabled: true, verticalScrollIndicatorVisibility: .automatic)
        grid.layoutIfNeeded()
        let collection = try #require(grid.subviews.compactMap { $0 as? UICollectionView }.first)
        collection.layoutIfNeeded()
        let path = IndexPath(item: 4, section: 0)
        let cell = try #require(collection.cellForItem(at: path))
        for top: CGFloat in [86, 50, 74, 108] {
            grid.update(data: items, layout: layout(top), isScrollEnabled: true, verticalScrollIndicatorVisibility: .automatic)
            grid.layoutIfNeeded()
            collection.layoutIfNeeded()
            #expect(grid.snapshotReloadCount == 0)
            #expect(grid.subviews.count == 1)
            #expect(collection.cellForItem(at: path) === cell)
            #expect(collection.layer.animation(forKey: "opacity") == nil)
        }
    }

    @Test
    func `hosting controller survives cell reuse`() {
        let cell = HostingCollectionViewCell<Text>()
        cell.setup(view: Text("First"), id: 1)
        let host = cell.contentView.subviews.first
        cell.prepareForReuse()
        cell.setup(view: Text("Second"), id: 2)
        #expect(cell.contentView.subviews.count == 1)
        #expect(cell.contentView.subviews.first === host)
    }
}

private final class SnapshotCountingGrid: UICollectionVGrid<Int, [Int], Int, Text> {
    private(set) var snapshotReloadCount = 0

    override func snapshotReload() {
        snapshotReloadCount += 1
        super.snapshotReload()
    }
}

private struct CollidingID: Hashable {
    let value: Int
    func hash(into hasher: inout Hasher) {
        hasher.combine(0)
    }
}

#endif
