import XCTest
@testable import JunTone

@MainActor
final class LyricsModelTests: XCTestCase {
    private func request(_ name: String) -> LyricsRequest {
        LyricsRequest(track: LibraryTrack(relativePath: name, sourceID: "primary"), title: name, artist: nil, musicBookmark: Data())
    }
    private func wait(_ condition: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Lyrics operation did not settle")
    }
    func testLateOldTrackCannotOverwriteNewTrackAndRepeatedContextIsDeduplicated() async throws {
        let service = PendingLyricsService(), model = LyricsModel(service: service)
        model.configure(request("old"))
        try await wait { await service.has("old") }
        model.configure(request("new"))
        try await wait { await service.has("new") }
        try await service.finish("new")
        try await wait { !model.isLoading }
        try await service.finish("old")
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(model.result.document?.lines.first?.text, "new")
        model.configure(request("new"))
        let count = await service.calls
        XCTAssertEqual(count, 2)
        model.configure(nil)
        try await wait { !model.isLoading }
        XCTAssertNil(model.result.document)
    }
    func testSaveAfterTrackChangeTargetsOriginalSongAndOnlyReloadsMatchingSong() async throws {
        let service = PendingLyricsService(), model = LyricsModel(service: service)
        let old = request("old"), current = request("current")
        let export = LyricDraft(document: try .parse(Data("draft".utf8))).export()
        let destination = URL(fileURLWithPath: "/unused.lrc")
        model.configure(current)
        try await wait { await service.has("current") }
        try await service.finish("current")
        try await wait { !model.isLoading }
        try await model.saveEdit(export, for: old.track.id, to: destination)
        let saved = await service.saved
        XCTAssertEqual(saved, old.track.id)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.result.document?.displayLines(hideBlanks: false).first?.text, "current")
        try await model.saveEdit(export, for: current.track.id, to: destination)
        try await wait { await service.has("current") }
        try await service.finish("current")
        try await wait { !model.isLoading }
        let calls = await service.calls
        XCTAssertEqual(calls, 2)
    }
    func testRealPlaybackClockPauseSeekAndStopLocateSameTimeline() async throws {
        let playback = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        let document = try LyricsDocument.parse(Data("[00:00]start\n[00:10]middle\n[00:30]later".utf8))
        playback.play(LibraryTrack(relativePath: "fixture.flac"), bookmark: Data())
        try await wait { !playback.isLoading }
        playback.togglePlayback()
        try await wait { !playback.isCommandRunning }
        playback.seek(to: 30)
        try await wait { !playback.isCommandRunning }
        XCTAssertEqual(playback.snapshot.state, .paused)
        XCTAssertEqual(document.activeIndex(at: playback.snapshot.position), 2)
        playback.seek(to: 10)
        try await wait { !playback.isCommandRunning }
        XCTAssertEqual(document.activeIndex(at: playback.snapshot.position), 1)
        playback.stop()
        try await wait { !playback.isCommandRunning }
        XCTAssertEqual(document.activeIndex(at: playback.snapshot.position), 0)
    }
}

private actor PendingLyricsService: LyricsServing {
    private var pending: [String: CheckedContinuation<LyricsLoadResult, Never>] = [:]
    private(set) var calls = 0
    func has(_ id: String) -> Bool { pending[id] != nil }
    func load(_ request: LyricsRequest?) async throws -> LyricsLoadResult {
        guard let request else { return LyricsLoadResult() }
        calls += 1
        return await withCheckedContinuation { pending[request.title] = $0 }
    }
    func finish(_ id: String) throws {
        let result = LyricsLoadResult(document: try .parse(Data("[00:01]\(id)".utf8)))
        pending.removeValue(forKey: id)?.resume(returning: result)
    }
    private(set) var saved: String?
    func perform(_ action: LyricsAction) async throws {
        if case .saveEdit(let id, _, _) = action { saved = id }
    }
}
