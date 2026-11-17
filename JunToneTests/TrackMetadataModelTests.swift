import XCTest
@testable import JunTone

@MainActor
final class TrackMetadataModelTests: XCTestCase {
    private func summary(bookmark: UInt8, paths: [String] = ["one.flac"]) -> LibraryFolderSummary {
        LibraryFolderSummary(name: "test", scan: FolderScanResult(audioCount: paths.count, skippedItemCount: 0, tracks: paths.map { LibraryTrack(relativePath: $0) }), bookmarkData: Data([bookmark]))
    }

    func testOldFolderResultCannotOverwriteSamePathInNewFolder() async throws {
        let service = ControlledMetadataService()
        let model = TrackMetadataModel(service: service)
        model.load(summary(bookmark: 1))
        await service.waitForStart()
        model.load(summary(bookmark: 2))
        try await settle(model)
        XCTAssertEqual(model.entries["one.flac"]?.title, "新目录标题")
        await service.finishOldRequest()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(model.entries["one.flac"]?.title, "新目录标题")
        XCTAssertEqual(model.warningCount, 0)
    }

    func testClearingFolderDiscardsLateResults() async throws {
        let service = ControlledMetadataService()
        let model = TrackMetadataModel(service: service)
        model.load(summary(bookmark: 1))
        await service.waitForStart()
        model.load(nil)
        await service.finishOldRequest()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(model.entries.isEmpty)
        XCTAssertFalse(model.isLoading)
    }

    func testOneFailureDoesNotPreventOtherTracks() async throws {
        let model = TrackMetadataModel(service: FailingMetadataService())
        model.load(summary(bookmark: 2, paths: ["bad.flac", "good.flac"]))
        try await settle(model)
        XCTAssertEqual(model.warningCount, 1)
        XCTAssertEqual(model.entries["good.flac"]?.title, "正常标题")
        let failed = try XCTUnwrap(model.entries["bad.flac"])
        XCTAssertEqual(failed.displayTitle(for: LibraryTrack(relativePath: "bad.flac")), "bad")
        XCTAssertTrue(failed.hasReadWarning)
    }

    private func settle(_ model: TrackMetadataModel) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while model.isLoading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertFalse(model.isLoading)
    }
}

private actor ControlledMetadataService: TrackMetadataProviding {
    private var pending: CheckedContinuation<TrackMetadata, Never>?
    private var waiter: CheckedContinuation<Void, Never>?
    func metadata(for track: LibraryTrack, bookmark: Data) async throws -> TrackMetadata {
        if bookmark == Data([1]) {
            return await withCheckedContinuation { continuation in
                pending = continuation
                waiter?.resume(); waiter = nil
            }
        }
        return TrackMetadata(title: "新目录标题")
    }
    func waitForStart() async {
        if pending != nil { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func finishOldRequest() { pending?.resume(returning: TrackMetadata(title: "旧目录标题")); pending = nil }
}

private struct FailingMetadataService: TrackMetadataProviding {
    func metadata(for track: LibraryTrack, bookmark: Data) async throws -> TrackMetadata {
        if track.relativePath == "bad.flac" { throw PlaybackError.fileUnavailable }
        return TrackMetadata(title: "正常标题")
    }
}
