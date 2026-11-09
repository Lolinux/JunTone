import XCTest
@testable import JunTone

@MainActor
final class PlaylistModelTests: XCTestCase {
    private func settle(_ model: PlaylistModel) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while model.isWorking && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertFalse(model.isWorking)
    }

    func testFailedReadCanRetryAndDoesNotMarkLoaded() async throws {
        let store = PlaylistModelStore()
        await store.fail(.invalidItems)
        let model = PlaylistModel(store: store)
        model.restoreIfNeeded(); try await settle(model)
        XCTAssertFalse(model.isLoaded)
        XCTAssertNotNil(model.errorMessage)
        model.restoreIfNeeded(); try await settle(model)
        XCTAssertTrue(model.isLoaded)
        XCTAssertNil(model.errorMessage)
    }

    func testPublishAfterCommitAndKeepOldSnapshotOnWriteFailure() async throws {
        let store = PlaylistModelStore()
        let model = PlaylistModel(store: store)
        model.restoreIfNeeded(); try await settle(model)
        model.create("通勤")
        XCTAssertTrue(model.playlists.isEmpty, "Uncommitted state must not appear as saved")
        try await settle(model)
        let before = try XCTUnwrap(model.playlists.first)
        await store.fail(.invalidName)
        model.rename(before, to: "new"); try await settle(model)
        XCTAssertEqual(model.playlists, [before])
        XCTAssertNotNil(model.errorMessage)
        model.clearError()
        XCTAssertNil(model.errorMessage)
    }

    func testStaleEditRefreshesCommittedRevisionBeforeNextEdit() async throws {
        let store = PlaylistModelStore()
        let model = PlaylistModel(store: store)
        model.restoreIfNeeded(); try await settle(model)
        model.create("原版"); try await settle(model)
        let old = try XCTUnwrap(model.playlists.first)
        let newer = SavedPlaylist(id: old.id, name: "外部更新", revision: "new")
        await store.replace([newer])
        await store.fail(.stale)
        model.rename(old, to: "过期"); try await settle(model)
        XCTAssertEqual(model.playlists, [newer])
        XCTAssertNotNil(model.errorMessage)
    }

    func testBusyWriterIsNotReplacedAndCreatedIDOnlyPublishesOnSuccess() async throws {
        let store = PlaylistModelStore()
        let model = PlaylistModel(store: store)
        model.restoreIfNeeded(); try await settle(model)
        model.create("one"); model.create("two")
        try await settle(model)
        XCTAssertEqual(model.playlists.map(\.name), ["one"])
        XCTAssertEqual(model.createdID, model.playlists[0].id)
        await store.fail(.invalidName)
        model.create("failed"); try await settle(model)
        XCTAssertEqual(model.createdID, model.playlists[0].id)
    }
}

private actor PlaylistModelStore: PlaylistStoring {
    private var lists: [SavedPlaylist] = []
    private var error: PlaylistError?
    func fail(_ error: PlaylistError) { self.error = error }
    func replace(_ lists: [SavedPlaylist]) { self.lists = lists }
    func loadPlaylists() async throws -> [SavedPlaylist] {
        try await Task.sleep(for: .milliseconds(5))
        if let error { self.error = nil; throw error }
        return lists
    }
    func editPlaylist(_ edit: PlaylistEdit) async throws -> [SavedPlaylist] {
        try await Task.sleep(for: .milliseconds(5))
        if let error { self.error = nil; throw error }
        switch edit {
        case let .create(id, name): lists.append(SavedPlaylist(id: id, name: name, revision: UUID().uuidString))
        default: break
        }
        return lists
    }
}
