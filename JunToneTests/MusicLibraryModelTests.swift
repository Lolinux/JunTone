import XCTest
@testable import JunTone

@MainActor
final class MusicLibraryModelTests: XCTestCase {
    func testCancelledBatchPublishesCommittedSourcesAndIgnoresLateProgress() async throws {
        let service = ControlledMusicLibrary(cancelBatch: true)
        var published: [[String: Data]] = []
        let model = MusicLibraryModel(service: service, sourcesChanged: { published.append($0) })
        model.add([URL(fileURLWithPath: "/test/a")])
        await service.waitForAdd()
        XCTAssertEqual(model.folders.count, 1)
        XCTAssertTrue(model.canCancel)
        model.cancel()
        try await waitUntil { !model.isWorking }
        XCTAssertEqual(model.activity?.state, .cancelled)
        XCTAssertEqual(model.folders.count, 1)
        XCTAssertNotEqual(model.activity?.progress, .metadata(completed: 99, total: 99))
        XCTAssertEqual(published.last?["a"], Data([1]))
    }

    func testUserActionDuringAvailabilityCheckIsQueuedRatherThanLost() async throws {
        let service = ControlledMusicLibrary(blockCheck: true)
        let model = MusicLibraryModel(service: service)
        model.checkAvailability()
        await service.waitForCheck()
        model.add([URL(fileURLWithPath: "/test/a")])
        await service.releaseCheck()
        try await waitUntil { !model.isWorking && model.folders.count == 1 }
        let adds = await service.adds
        XCTAssertEqual(adds, 1)
    }

    func testAvailabilityChangesReconcileAccessWithoutAnOpenMainView() async throws {
        let service = ControlledMusicLibrary()
        var access: [[String: Data]] = []
        let model = MusicLibraryModel(service: service, sourcesChanged: { access.append($0) })
        model.add([URL(fileURLWithPath: "/test/a")])
        try await waitUntil { !model.isWorking }
        XCTAssertEqual(access.last?["a"], Data([1]))
        await service.makeOffline()
        model.checkAvailability()
        try await waitUntil { !model.isWorking }
        XCTAssertTrue(access.last?.isEmpty == true)
        XCTAssertEqual(model.folders.first?.state, .offline)
        XCTAssertEqual(model.library.tracks.count, 1)
        XCTAssertFalse(model.canCancel)
    }

    func testReauthorizationDoesNotDescribeExistingTracksAsNewImports() async throws {
        let model = MusicLibraryModel(service: ControlledMusicLibrary())
        model.reauthorize("a", url: URL(fileURLWithPath: "/test/a"))
        try await waitUntil { !model.isWorking }
        XCTAssertEqual(model.activity?.title, "文件夹已重新连接")
        XCTAssertNil(model.activity?.scanReport)
    }

    func testExclusionsArePublishedWithoutDependingOnTheMainWindow() async throws {
        var excluded: Set<String> = []
        let model = MusicLibraryModel(service: ControlledMusicLibrary(), tracksExcluded: { excluded = $0 })
        model.add([URL(fileURLWithPath: "/test/a")])
        try await waitUntil { !model.isWorking }
        let track = try XCTUnwrap(model.library.tracks.first)
        model.setExcluded([track], true)
        try await waitUntil { !model.isWorking }
        XCTAssertEqual(excluded, [track.id])
        XCTAssertTrue(model.summary?.scan.tracks.isEmpty == true)
        model.setExcluded([track], false)
        try await waitUntil { !model.isWorking }
        XCTAssertTrue(excluded.isEmpty)
        XCTAssertEqual(model.summary?.scan.tracks, [track])
    }

    func testUnchangedChecksAndDuplicateBatchPublicationDoNotRebuildLibrary() async throws {
        let service = ControlledMusicLibrary()
        var sourceChanges = 0, exclusions = 0
        let model = MusicLibraryModel(service: service, sourcesChanged: { _ in sourceChanges += 1 }, tracksExcluded: { _ in exclusions += 1 })
        model.add([URL(fileURLWithPath: "/test/a")])
        try await waitUntil { !model.isWorking }
        // The service publishes both a batch callback and its identical final result.
        XCTAssertEqual(model.revision, 1)
        XCTAssertEqual(exclusions, 1)
        for _ in 0..<3 {
            model.checkAvailability()
            try await waitUntil { !model.isWorking }
        }
        XCTAssertEqual(model.revision, 1)
        XCTAssertEqual(sourceChanges, 1)
        XCTAssertEqual(exclusions, 1)
        await service.makeOffline()
        model.checkAvailability(); try await waitUntil { !model.isWorking }
        XCTAssertEqual(model.revision, 2)
        XCTAssertEqual(sourceChanges, 2)
        XCTAssertEqual(model.folders.first?.state, .offline)
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(predicate(), "Music library operation timed out")
    }
}

private actor ControlledMusicLibrary: MusicLibraryServing {
    private var current = MusicLibrarySnapshot()
    private let cancelBatch: Bool
    private var blockCheck: Bool
    private var addStarted = false
    private var addWaiter: CheckedContinuation<Void, Never>?
    private var checkGate: CheckedContinuation<Void, Never>?
    private var checkWaiter: CheckedContinuation<Void, Never>?
    private(set) var adds = 0
    init(cancelBatch: Bool = false, blockCheck: Bool = false) { self.cancelBatch = cancelBatch; self.blockCheck = blockCheck }
    func snapshot() -> MusicLibrarySnapshot { current }
    func perform(_ action: MusicLibraryAction, progress: LibraryProgressHandler?, changed: (@Sendable (MusicLibrarySnapshot) async -> Void)?) async throws -> MusicLibraryResult {
        switch action {
        case .add:
            adds += 1
            let track = LibraryTrack(relativePath: "one.flac", sourceID: "a")
            current = MusicLibrarySnapshot(folders: [MusicFolder(id: "a", name: "a", bookmark: Data([1]), revision: "1", location: "/test/a", state: .available, trackCount: 1)], tracks: [track], metadata: [track.id: TrackMetadata(title: "测试歌曲")])
            await changed?(current)
            addStarted = true; addWaiter?.resume(); addWaiter = nil
            if cancelBatch {
                do { try await Task.sleep(for: .seconds(10)) }
                catch { await progress?(.metadata(completed: 99, total: 99)); throw error }
            }
        case .checkAvailability:
            if blockCheck {
                blockCheck = false
                await withCheckedContinuation { checkGate = $0; checkWaiter?.resume(); checkWaiter = nil }
            }
        case .reauthorize:
            return MusicLibraryResult(snapshot: current, report: LibraryScanReport(added: 1, refreshed: 0, removed: 0, reused: 0))
        case .setExcluded(let tracks, let excluded):
            if excluded { current.excludedIDs.formUnion(tracks.map(\.id)) }
            else { current.excludedIDs.subtract(tracks.map(\.id)) }
        default: break
        }
        return MusicLibraryResult(snapshot: current)
    }
    func makeOffline() { current.folders[0].state = .offline }
    func waitForAdd() async { if !addStarted { await withCheckedContinuation { addWaiter = $0 } } }
    func waitForCheck() async { if checkGate == nil { await withCheckedContinuation { checkWaiter = $0 } } }
    func releaseCheck() { checkGate?.resume(); checkGate = nil }
}
