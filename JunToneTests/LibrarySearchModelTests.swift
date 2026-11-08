import XCTest
@testable import JunTone

@MainActor
final class LibrarySearchModelTests: XCTestCase {
    func testTypingRetainsRowsWhileDebouncingButNewLibraryClearsThem() async throws {
        let index = ControlledSearchIndex()
        let model = LibrarySearchModel(index: index)
        model.configure(summary())
        model.query = "slow"
        await index.waitForSlowQuery()
        XCTAssertTrue(model.isSearching)
        XCTAssertEqual(model.results, summary().scan.tracks)
        model.configure(summary("new"))
        XCTAssertTrue(model.results.isEmpty)
        try await settle(model)
        await index.finishSlowQuery()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(model.results.map(\.relativePath), ["new-context.flac"])
    }

    private func summary(_ revision: String = "old") -> LibraryFolderSummary {
        var value = indexFixture()
        value.indexRevision = revision
        return value
    }

    func testNewQueryCannotBeOverwrittenByLateOldQuery() async throws {
        let index = ControlledSearchIndex()
        let model = LibrarySearchModel(index: index)
        model.configure(summary())
        model.query = "slow"
        await index.waitForSlowQuery()
        model.query = "fast"
        try await settle(model)
        await index.finishSlowQuery()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(model.results.map(\.relativePath), ["fast.flac"])
    }

    func testNewLibraryContextRejectsLateResults() async throws {
        let index = ControlledSearchIndex()
        let model = LibrarySearchModel(index: index)
        model.configure(summary())
        model.query = "slow"
        await index.waitForSlowQuery()
        model.configure(summary("new"))
        try await settle(model)
        await index.finishSlowQuery()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(model.results.map(\.relativePath), ["new-context.flac"])
    }

    func testClearQueryRestoresAllTracksAndIgnoresPendingResult() async throws {
        let index = ControlledSearchIndex()
        let model = LibrarySearchModel(index: index)
        model.configure(summary())
        model.query = "slow"
        await index.waitForSlowQuery()
        model.query = ""
        await index.finishSlowQuery()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(model.results, summary().scan.tracks)
        XCTAssertFalse(model.isSearching)
    }

    func testSearchFailureCanBeClearedWithoutLosingLibrary() async throws {
        let model = LibrarySearchModel(index: ControlledSearchIndex())
        model.configure(summary())
        model.query = "error"
        try await settle(model)
        XCTAssertNotNil(model.errorMessage)
        model.query = ""
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.results.count, 4)
    }

    func testPersistedMetadataSeedsDisplayWithoutReader() {
        let model = TrackMetadataModel(service: ForbiddenMetadata())
        model.load(summary())
        XCTAssertEqual(model.entries, summary().indexedMetadata)
        XCTAssertFalse(model.isLoading)
    }

    func testSameConfigurationDoesNotRestartPendingOrCompletedSearch() async throws {
        let index = ControlledSearchIndex()
        let model = LibrarySearchModel(index: index)
        model.configure(summary())
        model.query = "slow"
        await index.waitForSlowQuery()
        model.configure(summary())
        await index.finishSlowQuery()
        try await settle(model)
        XCTAssertEqual(model.results.map(\.relativePath), ["old-result.flac"])
        let before = await index.searches
        model.configure(summary())
        XCTAssertFalse(model.isSearching)
        for _ in 0..<10 { await Task.yield() }
        let after = await index.searches
        XCTAssertEqual(after, before)
    }

    private func settle(_ model: LibrarySearchModel) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while model.isSearching && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertFalse(model.isSearching)
    }
}

private struct ForbiddenMetadata: TrackMetadataProviding {
    func metadata(for track: LibraryTrack, bookmark: Data) async throws -> TrackMetadata {
        XCTFail("Saved metadata must not be re-read from audio during restoration")
        throw PlaybackError.cannotDecode
    }
}

private actor ControlledSearchIndex: LibraryIndexStoring {
    private(set) var searches = 0
    private var pending: CheckedContinuation<[LibraryTrack], Never>?
    private var waiter: CheckedContinuation<Void, Never>?
    func load() async throws -> LibraryFolderSummary? { nil }
    func replace(_ summary: LibraryFolderSummary) async throws -> LibraryFolderSummary { summary }
    func update(_ summary: LibraryFolderSummary, reusing paths: Set<String>, expectedRevision: String) async throws -> LibraryFolderSummary { throw LibraryIndexError.invalidRecord }
    func search(_ query: String, revision: String) async throws -> [LibraryTrack] {
        searches += 1
        if query == "error" { throw LibraryIndexError.databaseUnavailable }
        if revision == "new" { return [LibraryTrack(relativePath: "new-context.flac")] }
        if query == "slow" {
            return await withCheckedContinuation { pending = $0; waiter?.resume(); waiter = nil }
        }
        return [LibraryTrack(relativePath: "fast.flac")]
    }
    func waitForSlowQuery() async {
        if pending != nil { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func finishSlowQuery() { pending?.resume(returning: [LibraryTrack(relativePath: "old-result.flac")]); pending = nil }
}
