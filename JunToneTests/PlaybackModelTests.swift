import XCTest
@testable import JunTone

@MainActor
final class PlaybackModelTests: XCTestCase {
    func testPauseSeekResumeStopAndReplay() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(LibraryTrack(relativePath: "one.flac"), bookmark: Data())
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing)
        model.togglePlayback()
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .paused)
        model.seek(to: 40)
        try await settle(model)
        XCTAssertEqual(model.snapshot.position, 40)
        XCTAssertEqual(model.snapshot.state, .paused)
        model.togglePlayback()
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing)
        model.stop()
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .stopped)
        XCTAssertEqual(model.snapshot.position, 0)
        XCTAssertFalse(model.canSeek)
        model.togglePlayback()
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing)
        model.reset()
        try await settle(model)
        XCTAssertNil(model.selectedTrack)
    }

    func testStoppingDuringLoadPreventsLateAutoplay() async throws {
        let engine = ModelTestEngine(delayLoad: true)
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(LibraryTrack(relativePath: "one.flac"), bookmark: Data())
        await engine.waitForLoad()
        model.stop()
        try await settle(model)
        await engine.finishLoad()
        for _ in 0..<20 { await Task.yield() }
        let plays = await engine.plays
        XCTAssertEqual(plays, 0)
        XCTAssertEqual(model.snapshot.state, .stopped)
        XCTAssertFalse(model.isLoading)
    }

    func testAccessFailureShowsErrorAndStopClearsIt() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles(fails: true))
        model.play(LibraryTrack(relativePath: "one.flac"), bookmark: Data())
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .failed)
        XCTAssertEqual(model.errorMessage, PlaybackError.accessDenied.localizedDescription)
        model.stop()
        try await settle(model)
        XCTAssertNil(model.errorMessage)
    }

    private func settle(_ model: PlaybackModel) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while (model.isLoading || model.isCommandRunning) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertFalse(model.isLoading || model.isCommandRunning, "Playback operation timed out")
    }
}

private struct ModelTestFiles: PlaybackFileProviding {
    var fails = false
    func open(_ track: LibraryTrack, bookmark: Data) async throws -> ScopedAudioFile {
        if fails { throw PlaybackError.accessDenied }
        let root = URL(fileURLWithPath: "/test")
        return ScopedAudioFile(url: root.appending(path: track.relativePath), root: root, access: RecordingAccess(root: root))
    }
}

private actor ModelTestEngine: AudioEngine {
    private var value = PlaybackSnapshot()
    private let delayLoad: Bool
    private var pending: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Void, Never>?
    private(set) var plays = 0
    init(delayLoad: Bool = false) { self.delayLoad = delayLoad }

    func load(_ file: ScopedAudioFile) async throws -> PlaybackSnapshot {
        if delayLoad {
            await withCheckedContinuation { continuation in
                pending = continuation
                waiter?.resume(); waiter = nil
            }
        }
        value = PlaybackSnapshot(state: .stopped, duration: 120)
        return value
    }
    func play() async throws -> PlaybackSnapshot { plays += 1; value.state = .playing; return value }
    func pause() async -> PlaybackSnapshot { value.state = .paused; return value }
    func stop() async -> PlaybackSnapshot { value.state = .stopped; value.position = 0; return value }
    func unload() async -> PlaybackSnapshot { value = PlaybackSnapshot(); return value }
    func seek(to seconds: TimeInterval) async throws -> PlaybackSnapshot { value.position = seconds; return value }
    func snapshot() async -> PlaybackSnapshot { value }
    func waitForLoad() async {
        if pending != nil { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func finishLoad() { pending?.resume(); pending = nil }
}
