import XCTest
@testable import JunTone

@MainActor
final class PlaybackVolumeTests: XCTestCase {
    private let tracks = ["one.flac", "two.flac"].map { LibraryTrack(relativePath: $0) }

    func testClampingInvalidValuesAndZeroVolumeRestore() {
        var volume = PlaybackVolume()
        XCTAssertEqual(volume.percent, 50)
        volume.setLevel(0.37)
        volume.setLevel(0)
        XCTAssertTrue(volume.isMuted)
        XCTAssertEqual(volume.output, 0)
        volume.toggleMute()
        XCTAssertEqual(volume.output, 0.37, accuracy: 0.001)
        volume.setLevel(-10)
        volume.toggleMute()
        XCTAssertEqual(volume.level, 0.37)
        volume.setLevel(10)
        XCTAssertEqual(volume.output, 1)
        let before = volume
        for value in [Double.nan, .infinity, -.infinity] { volume.setLevel(value); XCTAssertEqual(volume, before) }
        XCTAssertEqual(PlaybackVolume(level: .nan), PlaybackVolume())
        XCTAssertTrue(PlaybackVolume(level: 0).isMuted)
        XCTAssertEqual(PlaybackVolume(level: 10).output, 1)
    }

    func testMuteRetainsLevelAndRaisingSliderUnmutes() {
        var volume = PlaybackVolume(level: 0.27)
        volume.toggleMute()
        XCTAssertEqual(volume.level, 0.27)
        XCTAssertEqual(volume.sliderValue, 0)
        volume.toggleMute()
        XCTAssertEqual(volume.percent, 27)
        volume.toggleMute()
        volume.setLevel(0.64)
        XCTAssertFalse(volume.isMuted)
        XCTAssertEqual(volume.percent, 64)
    }

    func testPreferencesRestoreMuteAndRejectMalformedPayload() throws {
        let suite = "JunToneTests.Volume.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = PlaybackVolumePreferences(defaults: defaults)
        XCTAssertEqual(preferences.volume, PlaybackVolume())
        preferences.volume = PlaybackVolume(level: 0.37, isMuted: true)
        let reopened = PlaybackVolumePreferences(defaults: defaults)
        XCTAssertEqual(reopened.volume, PlaybackVolume(level: 0.37, isMuted: true))
        defaults.set(["level": "invalid", "muted": true], forKey: "playback.volume")
        XCTAssertEqual(reopened.volume, PlaybackVolume())
        defaults.set(["level": 9.0, "muted": false], forKey: "playback.volume")
        XCTAssertEqual(reopened.volume.output, 1)
    }

    func testPausedVolumeChangesDoNotResumeSeekOrReloadPlayback() async throws {
        let engine = VolumeTestEngine()
        let model = PlaybackModel(engine: engine, files: VolumeTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        model.togglePlayback()
        try await settle(model)
        model.seek(to: 40)
        try await settle(model)
        model.setVolume(0.23)
        try await settle(model)
        model.toggleMute()
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .paused)
        XCTAssertEqual(model.snapshot.position, 40)
        XCTAssertEqual(model.selectedTrack, tracks[0])
        let muted = await engine.snapshot()
        XCTAssertEqual(muted.volume, 0)
        model.toggleMute()
        try await settle(model)
        let output = await engine.snapshot()
        let plays = await engine.playVolumes
        XCTAssertEqual(output.volume, 0.23, accuracy: 0.001)
        XCTAssertEqual(plays.count, 1)
        model.reset()
        try await settle(model)
    }

    func testVolumeSurvivesStopResetTrackChangesAndNaturalCompletion() async throws {
        let engine = VolumeTestEngine()
        let model = PlaybackModel(engine: engine, files: VolumeTestFiles())
        model.setVolume(0.31)
        try await settle(model)
        XCTAssertNil(model.selectedTrack)
        XCTAssertEqual(model.snapshot.state, .idle)
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        model.stop()
        try await settle(model)
        model.togglePlayback()
        try await settle(model)
        await engine.complete()
        try await waitUntil { model.selectedTrack == self.tracks[1] && !model.isLoading }
        model.toggleMute()
        try await settle(model)
        model.reset()
        try await settle(model)
        XCTAssertTrue(model.volume.isMuted)
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        let plays = await engine.playVolumes
        XCTAssertEqual(plays, [Float(0.31), 0.31, 0.31, 0])
        model.reset()
        try await settle(model)
    }

    func testRestoredMutedPreferenceAppliesBeforeFirstPlayWithoutAutoplay() async throws {
        let suite = "JunToneTests.VolumeModel.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = PlaybackVolumePreferences(defaults: defaults)
        preferences.volume = PlaybackVolume(level: 0.42, isMuted: true)
        let engine = VolumeTestEngine()
        let model = PlaybackModel(engine: engine, files: VolumeTestFiles(), volumePreferences: preferences)
        XCTAssertEqual(model.snapshot.state, .idle)
        XCTAssertNil(model.selectedTrack)
        let initialPlays = await engine.playVolumes
        XCTAssertTrue(initialPlays.isEmpty)
        model.play(tracks[0], bookmark: Data())
        try await settle(model)
        let plays = await engine.playVolumes
        XCTAssertEqual(plays, [0])
        model.toggleMute()
        try await settle(model)
        let reopened = PlaybackModel(engine: VolumeTestEngine(), files: VolumeTestFiles(), volumePreferences: preferences)
        XCTAssertEqual(reopened.volume, PlaybackVolume(level: 0.42))
        model.reset()
        try await settle(model)
    }

    func testVolumeChangedWhileLoadingIsAppliedBeforePlaybackStarts() async throws {
        let engine = VolumeTestEngine(blockLoad: true)
        let model = PlaybackModel(engine: engine, files: VolumeTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        await engine.waitForLoad()
        model.setVolume(0.19)
        model.toggleMute()
        await engine.releaseLoad()
        try await settle(model)
        let plays = await engine.playVolumes
        XCTAssertEqual(plays, [0])
        XCTAssertTrue(model.volume.isMuted)
        model.next()
        try await settle(model)
        let nextPlays = await engine.playVolumes
        XCTAssertEqual(nextPlays, [0, 0])
        model.reset()
        try await settle(model)
    }

    func testRapidChangesAreCoalescedAndStopCannotDiscardLatestVolume() async throws {
        let engine = VolumeTestEngine(blockVolume: true)
        let model = PlaybackModel(engine: engine, files: VolumeTestFiles())
        model.setVolume(0.2)
        await engine.waitForVolume()
        for percent in 21...79 { model.setVolume(Double(percent) / 100) }
        model.stop()
        await engine.releaseVolume()
        try await settle(model)
        let output = await engine.snapshot()
        let writes = await engine.volumeWrites
        XCTAssertEqual(output.volume, 0.79, accuracy: 0.001)
        XCTAssertEqual(writes, [Float(0.2), 0.79])
        XCTAssertEqual(model.volume.percent, 79)
        XCTAssertEqual(model.snapshot.state, .stopped)
    }

    private func settle(_ model: PlaybackModel) async throws {
        try await waitUntil { !model.isLoading && !model.isCommandRunning && !model.isApplyingVolume }
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(predicate(), "Volume operation timed out")
    }
}

private struct VolumeTestFiles: PlaybackFileProviding {
    func open(_ track: LibraryTrack, bookmark: Data) async throws -> ScopedAudioFile {
        let root = URL(fileURLWithPath: "/test")
        return ScopedAudioFile(url: root.appending(path: track.relativePath), root: root, access: RecordingAccess(root: root))
    }
}

private actor VolumeTestEngine: AudioEngine {
    private var value = PlaybackSnapshot()
    private var volume: Float = 0.5
    private var blockLoad: Bool
    private var blockVolume: Bool
    private var loadGate: CheckedContinuation<Void, Never>?
    private var loadWaiter: CheckedContinuation<Void, Never>?
    private var volumeGate: CheckedContinuation<Void, Never>?
    private var volumeWaiter: CheckedContinuation<Void, Never>?
    private(set) var playVolumes: [Float] = []
    private(set) var volumeWrites: [Float] = []

    init(blockLoad: Bool = false, blockVolume: Bool = false) {
        self.blockLoad = blockLoad
        self.blockVolume = blockVolume
    }

    func load(_ file: ScopedAudioFile, gain: ReplayGainAdjustment? = nil) async throws -> PlaybackSnapshot {
        if blockLoad {
            blockLoad = false
            await withCheckedContinuation { loadGate = $0; loadWaiter?.resume(); loadWaiter = nil }
        }
        try Task.checkCancellation()
        value = PlaybackSnapshot(state: .stopped, duration: 120)
        return snapshot()
    }
    func setVolume(_ volume: Float) async {
        if blockVolume {
            blockVolume = false
            await withCheckedContinuation { volumeGate = $0; volumeWaiter?.resume(); volumeWaiter = nil }
        }
        self.volume = volume
        volumeWrites.append(volume)
    }
    func play() -> PlaybackSnapshot { playVolumes.append(volume); value.state = .playing; value.completedNaturally = false; return snapshot() }
    func pause() -> PlaybackSnapshot { value.state = .paused; return snapshot() }
    func stop() -> PlaybackSnapshot { value.state = .stopped; value.position = 0; return snapshot() }
    func unload() -> PlaybackSnapshot { value = PlaybackSnapshot(); return snapshot() }
    func seek(to seconds: TimeInterval) -> PlaybackSnapshot { value.position = seconds; return snapshot() }
    func snapshot() -> PlaybackSnapshot { value.volume = volume; return value }
    func complete() { value.state = .ended; value.completedNaturally = true }
    func waitForLoad() async { if loadGate == nil { await withCheckedContinuation { loadWaiter = $0 } } }
    func releaseLoad() { loadGate?.resume(); loadGate = nil }
    func waitForVolume() async { if volumeGate == nil { await withCheckedContinuation { volumeWaiter = $0 } } }
    func releaseVolume() { volumeGate?.resume(); volumeGate = nil }
}
