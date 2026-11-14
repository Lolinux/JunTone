import XCTest
@testable import JunTone

@MainActor
final class LibraryRowsModelTests: XCTestCase {
    private func library(_ count: Int = 4) -> MusicLibrarySnapshot {
        let tracks = (0..<count).map { LibraryTrack(relativePath: "\($0).flac", sourceID: "source") }
        let tags = Dictionary(uniqueKeysWithValues: tracks.enumerated().map { ($0.element.id, TrackMetadata(title: "歌曲 \(count - $0.offset)", artist: $0.offset % 2 == 0 ? "周杰伦" : "测试", album: "专辑")) })
        return MusicLibrarySnapshot(folders: [MusicFolder(id: "source", name: "Fixture", bookmark: Data([1]), revision: "one", location: "/fixture", state: .available, trackCount: count)], tracks: tracks, metadata: tags)
    }
    private func wait(_ condition: @MainActor () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(6)
        while !(await condition()) && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(2)) }
        let result = await condition(); XCTAssertTrue(result)
    }
    func testTenThousandRowsPrepareWhileMainActorContinuesAndKeepNaturalOrder() async throws {
        let value = library(10_000), model = LibraryRowsModel()
        model.update(value.tracks, in: value, order: [LibraryTableData.titleOrder])
        var heartbeats = 0
        let heartbeat = Task { @MainActor in
            while model.isPreparing && !Task.isCancelled { heartbeats += 1; await Task.yield() }
        }
        try await wait { !model.isPreparing }; heartbeat.cancel()
        XCTAssertGreaterThan(heartbeats, 0, "Sorting must not monopolize the main actor")
        XCTAssertEqual(model.rows.count, 10_000)
        XCTAssertEqual(model.rows.first?.title, "歌曲 1"); XCTAssertEqual(model.rows.last?.title, "歌曲 10000")
        XCTAssertEqual(Set(model.rows.map(\.id)).count, 10_000)
    }
    func testBackgroundComparatorMatchesExistingSortRulesAndHonorsCancellation() async throws {
        let value = library(37), preparer = LibraryRowsPreparer()
        for order in [[LibraryTableData.titleOrder], [KeyPathComparator(\LibraryTableRow.artist, comparator: .localizedStandard, order: .reverse)]] {
            let result = try await preparer.prepare(value.tracks.reversed(), in: value, order: order)
            XCTAssertEqual(result, LibraryTableData.rows(value.tracks.reversed(), in: value, order: order))
        }
        let cancelled = Task { try await preparer.prepare(value.tracks, in: value, order: []) }
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail("Cancelled sort must not publish rows") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
    func testLateResultCannotOverwriteNewFilterAndUnchangedRequestIsCoalesced() async throws {
        let value = library(), preparer = HeldRowsPreparer(), model = LibraryRowsModel(preparer: preparer)
        model.update(value.tracks, in: value, order: [])
        try await wait { await preparer.calls == 1 }
        model.update([value.tracks[1]], in: value, order: [])
        model.update([value.tracks[1]], in: value, order: [])
        try await wait { await preparer.calls == 2 }
        await preparer.finish(2)
        try await wait { !model.isPreparing }
        XCTAssertEqual(model.rows.map(\.track), [value.tracks[1]])
        await preparer.finish(1)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(model.rows.map(\.track), [value.tracks[1]])
        let calls = await preparer.calls; XCTAssertEqual(calls, 2)
    }
    func testSortChangeRetainsValidRowsUntilNewOrderIsReady() async throws {
        let value = library(), preparer = HeldRowsPreparer(), model = LibraryRowsModel(preparer: preparer)
        model.update(value.tracks, in: value, order: [LibraryTableData.titleOrder])
        try await wait { await preparer.calls == 1 }; await preparer.finish(1)
        try await wait { !model.isPreparing }; let original = model.rows
        model.update(value.tracks, in: value, order: [KeyPathComparator(\LibraryTableRow.title, comparator: .localizedStandard, order: .reverse)])
        XCTAssertEqual(model.rows, original); XCTAssertTrue(model.isPreparing)
        try await wait { await preparer.calls == 2 }; await preparer.finish(2)
        try await wait { !model.isPreparing }
        XCTAssertEqual(model.rows.map(\.id), original.reversed().map(\.id))
    }
    func testChangedSourceAvailabilityAndEmptyFilterRemoveOldClickableRows() async throws {
        var value = library(); let preparer = HeldRowsPreparer(), model = LibraryRowsModel(preparer: preparer)
        model.update(value.tracks, in: value, order: [])
        try await wait { await preparer.calls == 1 }; await preparer.finish(1); try await wait { !model.isPreparing }
        value.folders[0].state = .offline
        model.update(value.tracks, in: value, order: [])
        XCTAssertTrue(model.rows.isEmpty)
        try await wait { await preparer.calls == 2 }; await preparer.finish(2); try await wait { !model.isPreparing }
        XCTAssertTrue(model.rows.allSatisfy { !$0.state.canPlay })
        model.update([], in: value, order: [])
        XCTAssertTrue(model.rows.isEmpty); XCTAssertFalse(model.isPreparing)
    }
    func testCompletionRevisionNeverAnnouncesTransientEmptyRows() async throws {
        let value = library(), preparer = HeldRowsPreparer(), model = LibraryRowsModel(preparer: preparer)
        model.update(value.tracks, in: value, order: [])
        try await wait { await preparer.calls == 1 }; await preparer.finish(1); try await wait { !model.isPreparing }
        let committed = model.resultRevision
        model.update([value.tracks[1]], in: value, order: [])
        XCTAssertTrue(model.rows.isEmpty); XCTAssertTrue(model.isPreparing)
        XCTAssertEqual(model.resultRevision, committed, "Selection cleanup must observe only committed results")
        try await wait { await preparer.calls == 2 }; await preparer.finish(2); try await wait { !model.isPreparing }
        XCTAssertNotEqual(model.resultRevision, committed)
        XCTAssertEqual(model.rows.map(\.track), [value.tracks[1]])
    }
    func testFailedPreparationCanRetrySameRequestWithoutReplacingLibrary() async throws {
        let value = library(), preparer = HeldRowsPreparer(), model = LibraryRowsModel(preparer: preparer)
        model.update(value.tracks, in: value, order: [])
        try await wait { await preparer.calls == 1 }; await preparer.fail(1); try await wait { !model.isPreparing }
        XCTAssertNotNil(model.errorMessage)
        model.update(value.tracks, in: value, order: [])
        try await wait { await preparer.calls == 2 }; await preparer.finish(2); try await wait { !model.isPreparing }
        XCTAssertNil(model.errorMessage); XCTAssertEqual(model.rows.count, 4)
    }
}

private actor HeldRowsPreparer: LibraryRowsPreparing {
    private(set) var calls = 0
    private struct Request {
        let rows: [LibraryTableRow]
        let continuation: CheckedContinuation<[LibraryTableRow], Error>
    }
    private var pending: [Int: Request] = [:]
    func prepare(_ tracks: [LibraryTrack], in library: MusicLibrarySnapshot, order: [KeyPathComparator<LibraryTableRow>]) async throws -> [LibraryTableRow] {
        calls += 1; let id = calls
        let rows = LibraryTableData.rows(tracks, in: library, order: order)
        return try await withCheckedThrowingContinuation { pending[id] = Request(rows: rows, continuation: $0) }
    }
    func finish(_ id: Int) { if let request = pending.removeValue(forKey: id) { request.continuation.resume(returning: request.rows) } }
    func fail(_ id: Int) { pending.removeValue(forKey: id)?.continuation.resume(throwing: LibraryIndexError.invalidRecord) }
}
