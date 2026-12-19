//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import Foundation
import JellyfinAPI
@testable import Swiftfin
import XCTest

@MainActor
final class ItemRecordTests: XCTestCase {
    private func patch(
        key: String,
        ticks: Int = 100,
        played: Bool = false,
        favorite: Bool = false,
        name: String = "Deserts",
        scope: ItemPatch.Scope = .partial
    ) throws -> ItemPatch {
        let object: [String: Any] = [
            "Id": "episode", "Name": name, "Type": "Episode",
            "UserData": [
                "Key": key,
                "ItemId": "episode",
                "PlaybackPositionTicks": ticks,
                "Played": played,
                "IsFavorite": favorite,
                "PlayCount": 1
            ]
        ]
        let value = try JSONDecoder().decode(BaseItemDto.self, from: JSONSerialization.data(withJSONObject: object))
        return ItemPatch.decoded(value, object: object, scope: scope)
    }

    private func loadedRecord() throws -> ItemRecord {
        let record = ItemRecord(id: "episode")
        try record.merge(patch(key: "318408001004", scope: .fullItem), revision: 1, program: nil)
        return record
    }

    func testAlternatingListAndDetailKeysDoNotRequestRefresh() throws {
        let record = try loadedRecord()
        for revision in UInt64(2) ... 21 {
            let isList = revision.isMultiple(of: 2)
            let key = isList ? "00ac38b6-5602-d7e1-841f-60de17118266" : "318408001004"
            let update = try record.merge(patch(key: key, scope: isList ? .partial : .fullItem), revision: revision, program: nil)
            XCTAssertFalse(update.hasChanges, "Bookkeeping key differences must not schedule another season refresh")
            XCTAssertEqual(record.confirmedUserData?.key, key, "Keep the server value without emitting a playback change")
        }
    }

    func testPlaybackProgressStillRequestsRefresh() throws {
        let record = try loadedRecord()
        let update = try record.merge(patch(key: "list-key", ticks: 200), revision: 2, program: nil)
        XCTAssertTrue(update.userDataChanged)
        XCTAssertFalse(update.metadataChanged)
    }

    func testWatchedAndFavoriteChangesStillRequestRefresh() throws {
        for change in [(true, false), (false, true)] {
            let record = try loadedRecord()
            let update = try record.merge(patch(key: "list-key", played: change.0, favorite: change.1), revision: 2, program: nil)
            XCTAssertTrue(update.userDataChanged)
        }
    }

    func testClearingUserDataStillRequestsRefresh() throws {
        let record = try loadedRecord()
        let empty = ItemPatch(value: BaseItemDto(id: "episode"), fields: ["Id"], scope: .fullItem)
        let update = try record.merge(empty, revision: 2, program: nil)
        XCTAssertTrue(update.userDataChanged)
        XCTAssertNil(record.confirmedUserData)
    }

    func testMetadataChangesStillRequestRefresh() throws {
        let record = try loadedRecord()
        let update = try record.merge(patch(key: "list-key", name: "Updated title"), revision: 2, program: nil)
        XCTAssertTrue(update.metadataChanged)
        XCTAssertFalse(update.userDataChanged)
    }

    private func playbackPatch(ticks: Int, date: TimeInterval, scope: ItemPatch.Scope = .partial) throws -> ItemPatch {
        var value = try patch(key: scope == .fullItem ? "318408001003" : "list-key", ticks: ticks, played: true).value
        value.userData?.lastPlayedDate = Date(timeIntervalSince1970: date)
        value.userData?.playedPercentage = Double(ticks) / 31_322_140_000 * 100
        return try ItemPatch.snapshot(value, scope: scope)
    }

    func testStaleDetailCannotRewindProgressAndRestartRefreshLoop() throws {
        let record = ItemRecord(id: "episode")
        // Captured Jungles responses: list has 13m15s watched; detail has 5m32s.
        let fresh = try playbackPatch(ticks: 7_949_610_000, date: 1_794_052_558.92085)
        let stale = try playbackPatch(ticks: 3_323_319_990, date: 1_794_052_095.439179, scope: .fullItem)
        try record.merge(fresh, revision: 1, program: nil)
        for revision in UInt64(2) ... 21 {
            let update = try record.merge(revision.isMultiple(of: 2) ? stale : fresh, revision: revision, program: nil)
            XCTAssertEqual(record.confirmedUserData?.playbackPositionTicks, 7_949_610_000)
            XCTAssertFalse(update.userDataChanged, "Alternating endpoint snapshots must settle instead of triggering another refresh")
        }
    }

    func testNewerPlaybackCanRewindOrComplete() throws {
        let record = ItemRecord(id: "episode")
        try record.merge(playbackPatch(ticks: 1000, date: 1000), revision: 1, program: nil)
        for (revision, ticks) in [(UInt64(2), 500), (UInt64(3), 0)] {
            let update = try record.merge(
                playbackPatch(ticks: ticks, date: 1000 + Double(revision), scope: .fullItem),
                revision: revision,
                program: nil
            )
            XCTAssertTrue(update.userDataChanged)
            XCTAssertEqual(record.confirmedUserData?.playbackPositionTicks, ticks)
        }
    }

    func testStalePlaybackDoesNotBlockUnrelatedItemChanges() throws {
        let record = ItemRecord(id: "episode")
        try record.merge(playbackPatch(ticks: 1000, date: 2000), revision: 1, program: nil)
        var oldValue = try playbackPatch(ticks: 500, date: 1000).value
        oldValue.name = "Updated name"
        oldValue.userData?.isFavorite = true
        let update = try record.merge(ItemPatch.snapshot(oldValue, scope: .fullItem), revision: 2, program: nil)
        XCTAssertEqual(record.confirmedUserData?.playbackPositionTicks, 1000)
        XCTAssertEqual(record.confirmedUserData?.isFavorite, true)
        XCTAssertTrue(update.metadataChanged)
        XCTAssertTrue(update.userDataChanged)
    }

    func testExplicitUnplayedUpdateRemainsAuthoritative() throws {
        let record = ItemRecord(id: "episode")
        try record.merge(playbackPatch(ticks: 1000, date: 2000), revision: 1, program: nil)
        var value = try playbackPatch(ticks: 0, date: 1000).value
        value.userData?.isPlayed = false
        let snapshot = try ItemPatch.snapshot(value)
        let write = ItemPatch(value: value, fields: ["UserData"], userDataFields: snapshot.userDataFields, userDataIsAuthoritative: true)
        let update = try record.merge(write, revision: 2, program: nil)
        XCTAssertTrue(update.userDataChanged)
        XCTAssertEqual(record.confirmedUserData?.playbackPositionTicks, 0)
        XCTAssertEqual(record.confirmedUserData?.isPlayed, false)
    }

    func testStaleSnapshotDoesNotAdvancePlaybackFieldRevision() throws {
        let record = ItemRecord(id: "episode")
        try record.merge(playbackPatch(ticks: 1000, date: 2000), revision: 1, program: nil)
        try record.merge(playbackPatch(ticks: 500, date: 1000, scope: .fullItem), revision: 3, program: nil)
        // An overlapping request began before the stale response's request but
        // carries newer server progress, which must still be accepted.
        try record.merge(playbackPatch(ticks: 1500, date: 3000), revision: 2, program: nil)
        XCTAssertEqual(record.confirmedUserData?.playbackPositionTicks, 1500)
    }
}
