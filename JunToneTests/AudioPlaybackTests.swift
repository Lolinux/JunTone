import AVFoundation
import XCTest
@testable import JunTone

final class AudioPlaybackTests: XCTestCase {
    private func fixtureDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func wave(in directory: URL, silent: Bool = false, seconds: Double = 2, sampleRate: Double = 44100, channels: AVAudioChannelCount = 1) throws -> URL {
        let url = directory.appending(path: "中文 测试.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * sampleRate)))
        buffer.frameLength = buffer.frameCapacity
        let pointers = try XCTUnwrap(buffer.floatChannelData)
        for channel in 0..<Int(channels) {
            for i in 0..<Int(buffer.frameLength) { pointers[channel][i] = silent ? 0 : Float(sin(Double(i) * 440 * 2 * .pi / sampleRate) * 0.1) }
        }
        let output = try AVAudioFile(forWriting: url, settings: format.settings)
        try output.write(from: buffer)
        return url
    }

    func testNativePlayPauseSeekResumeStopAndLeaseRelease() async throws {
        let root = try fixtureDirectory()
        let url = try wave(in: root)
        let access = RecordingAccess(root: root)
        let engine = NativeAudioEngine(volume: 0)
        let loaded = try await engine.load(ScopedAudioFile(url: url, root: root, access: access))
        XCTAssertEqual(loaded.duration, 2, accuracy: 0.02)
        _ = try await engine.play()
        try await Task.sleep(for: .milliseconds(150))
        let playing = await engine.snapshot()
        XCTAssertEqual(playing.state, .playing)
        XCTAssertGreaterThan(playing.position, 0.03)
        let paused = await engine.pause()
        try await Task.sleep(for: .milliseconds(80))
        let stillPaused = await engine.snapshot()
        XCTAssertEqual(stillPaused.position, paused.position, accuracy: 0.02)
        let sought = try await engine.seek(to: 1)
        XCTAssertEqual(sought.state, .paused)
        XCTAssertEqual(sought.position, 1, accuracy: 0.02)
        _ = try await engine.play()
        try await Task.sleep(for: .milliseconds(80))
        let resumed = await engine.snapshot()
        XCTAssertGreaterThan(resumed.position, 1.02)
        let stopped = await engine.stop()
        XCTAssertEqual(stopped.state, .stopped)
        XCTAssertEqual(stopped.position, 0)
        XCTAssertEqual(access.stops, 1)
    }

    func testNaturalCompletionAndReplay() async throws {
        let root = try fixtureDirectory()
        let engine = NativeAudioEngine(volume: 0)
        _ = try await engine.load(ScopedAudioFile(url: wave(in: root), root: root, access: RecordingAccess(root: root)))
        _ = try await engine.play()
        _ = try await engine.seek(to: 1.85)
        let deadline = ContinuousClock.now + .seconds(3)
        var result = await engine.snapshot()
        while result.state == .playing && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            result = await engine.snapshot()
        }
        XCTAssertEqual(result.state, .ended)
        XCTAssertTrue(result.completedNaturally)
        XCTAssertEqual(result.position, result.duration)
        let replay = try await engine.play()
        XCTAssertEqual(replay.state, .playing)
        XCTAssertFalse(replay.completedNaturally)
        XCTAssertLessThan(replay.position, 0.2)
        _ = await engine.stop()
    }

    @MainActor
    func testNativeQueueAdvancesOnCompletionAndStopsAtLastTrack() async throws {
        let root = try fixtureDirectory()
        let first = try wave(in: root)
        let second = root.appending(path: "second.wav")
        try FileManager.default.copyItem(at: first, to: second)
        let tracks = [first, second].map { LibraryTrack(relativePath: $0.lastPathComponent) }
        let access = RecordingAccess(root: root)
        let model = PlaybackModel(engine: NativeAudioEngine(volume: 0), files: PlaybackFileAccess(access: access), initialVolume: PlaybackVolume(isMuted: true))
        func waitUntil(_ predicate: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while !predicate() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(predicate(), "Native queue state timed out")
        }
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await waitUntil { !model.isLoading }
        XCTAssertEqual(model.snapshot.state, .playing)
        model.seek(to: model.snapshot.duration - 0.15)
        try await waitUntil { model.selectedTrack == tracks[1] && !model.isLoading }
        XCTAssertEqual(model.snapshot.state, .playing)
        XCTAssertEqual(access.stops, 1)
        model.seek(to: model.snapshot.duration - 0.15)
        try await waitUntil { model.snapshot.state == .ended }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(model.selectedTrack, tracks[1])
        XCTAssertFalse(model.canPlayNext)
        model.stop()
        try await waitUntil { !model.isCommandRunning }
        XCTAssertEqual(access.stops, 2)
    }

    @MainActor
    func testNativeCompletionDrivesRepeatAndRandomModes() async throws {
        let root = try fixtureDirectory()
        let first = try wave(in: root)
        let second = root.appending(path: "second.wav")
        try FileManager.default.copyItem(at: first, to: second)
        let tracks = [first, second].map { LibraryTrack(relativePath: $0.lastPathComponent) }
        func waitUntil(_ predicate: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while !predicate() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(predicate(), "Native playback mode timed out")
        }
        for mode in [PlaybackMode.repeatOne, .repeatAll, .shuffle] {
            let access = RecordingAccess(root: root)
            let model = PlaybackModel(engine: NativeAudioEngine(volume: 0), files: PlaybackFileAccess(access: access), initialVolume: PlaybackVolume(isMuted: true))
            model.mode = mode
            model.play(tracks[1], in: tracks, bookmark: Data())
            try await waitUntil { !model.isLoading }
            model.seek(to: model.snapshot.duration - 0.15)
            try await waitUntil { !model.isCommandRunning }
            try await waitUntil {
                model.snapshot.state == .playing && !model.isLoading && model.snapshot.position < 0.5 &&
                model.selectedTrack == tracks[mode == .repeatOne ? 1 : 0]
            }
            XCTAssertEqual(model.mode, mode)
            model.stop()
            try await waitUntil { !model.isCommandRunning }
            XCTAssertEqual(access.stops, 2)
        }
    }

    func testNativeVolumeUpdatesPausedPlayerAndSurvivesReload() async throws {
        let root = try fixtureDirectory()
        let url = try wave(in: root, silent: true)
        let access = RecordingAccess(root: root)
        let engine = NativeAudioEngine(volume: 0.27)
        _ = try await engine.load(ScopedAudioFile(url: url, root: root, access: access))
        let loaded = await engine.snapshot()
        XCTAssertEqual(loaded.volume, 0.27, accuracy: 0.001)
        _ = try await engine.play()
        await engine.setVolume(0.64)
        let playing = await engine.snapshot()
        XCTAssertEqual(playing.state, .playing)
        XCTAssertEqual(playing.volume, 0.64, accuracy: 0.001)
        let paused = await engine.pause()
        await engine.setVolume(0)
        let muted = await engine.snapshot()
        XCTAssertEqual(muted.state, .paused)
        XCTAssertEqual(muted.position, paused.position, accuracy: 0.01)
        XCTAssertEqual(muted.volume, 0)
        await engine.setVolume(0.31)
        _ = await engine.stop()
        _ = try await engine.load(ScopedAudioFile(url: url, root: root, access: access))
        let reloaded = await engine.snapshot()
        XCTAssertEqual(reloaded.volume, 0.31, accuracy: 0.001)
        _ = await engine.unload()
        XCTAssertEqual(access.stops, 2)
    }

    func testNativeVolumeClampsAndRejectsNonFiniteValues() async throws {
        let root = try fixtureDirectory()
        let engine = NativeAudioEngine(volume: -2)
        let initial = await engine.snapshot()
        XCTAssertEqual(initial.volume, 0)
        _ = try await engine.load(ScopedAudioFile(url: wave(in: root, silent: true), root: root, access: RecordingAccess(root: root)))
        await engine.setVolume(2)
        let loud = await engine.snapshot()
        XCTAssertEqual(loud.volume, 1)
        for value in [Float.nan, .infinity, -.infinity] { await engine.setVolume(value) }
        let unchanged = await engine.snapshot()
        XCTAssertEqual(unchanged.volume, 1)
        await engine.setVolume(-2)
        let silent = await engine.snapshot()
        XCTAssertEqual(silent.volume, 0)
        _ = await engine.unload()
        let invalid = NativeAudioEngine(volume: .nan)
        let fallback = await invalid.snapshot()
        XCTAssertEqual(fallback.volume, 0.5)
    }

    @MainActor
    func testRemovingPlayingSourceUnloadsNativePlayerAndReleasesItsFileLease() async throws {
        let root = try fixtureDirectory()
        let file = try wave(in: root, silent: true)
        let access = MultiFolderAccess()
        let bookmark = try access.createBookmark(for: root)
        let model = PlaybackModel(engine: NativeAudioEngine(volume: 0), files: PlaybackFileAccess(access: access), initialVolume: PlaybackVolume(isMuted: true))
        let track = LibraryTrack(relativePath: file.lastPathComponent, sourceID: "source")
        model.play(track, in: [track], bookmarks: ["source": bookmark])
        var deadline = ContinuousClock.now + .seconds(3)
        while model.isLoading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(model.snapshot.state, .playing)
        XCTAssertEqual(access.starts, 1)
        XCTAssertEqual(access.stops, 0)
        model.reconcileSources([:])
        deadline = ContinuousClock.now + .seconds(3)
        while model.isCommandRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(model.snapshot.state, .idle)
        XCTAssertNil(model.selectedTrack)
        XCTAssertEqual(access.stops, 1)
    }

    func testSeekClampsAndRejectsNonFiniteValues() async throws {
        let root = try fixtureDirectory()
        let engine = NativeAudioEngine(volume: 0)
        _ = try await engine.load(ScopedAudioFile(url: wave(in: root), root: root, access: RecordingAccess(root: root)))
        let beginning = try await engine.seek(to: -100)
        XCTAssertEqual(beginning.position, 0)
        let end = try await engine.seek(to: 100)
        XCTAssertEqual(end.state, .ended)
        XCTAssertFalse(end.completedNaturally)
        XCTAssertEqual(end.position, 2, accuracy: 0.02)
        do { _ = try await engine.seek(to: .nan); XCTFail("NaN must not reach AVAudioPlayer") }
        catch { XCTAssertEqual(error as? PlaybackError, .invalidSeek) }
        _ = await engine.unload()
    }

    func testInvalidAudioCanBeFollowedByValidPlayback() async throws {
        let root = try fixtureDirectory()
        let bad = root.appending(path: "broken.flac")
        try Data("not audio".utf8).write(to: bad)
        let access = RecordingAccess(root: root)
        let engine = NativeAudioEngine(volume: 0)
        do {
            _ = try await engine.load(ScopedAudioFile(url: bad, root: root, access: access))
            XCTFail("Invalid media must be rejected")
        } catch { XCTAssertEqual(error as? PlaybackError, .cannotDecode) }
        XCTAssertEqual(access.stops, 1)
        _ = try await engine.load(ScopedAudioFile(url: wave(in: root), root: root, access: access))
        let result = try await engine.play()
        XCTAssertEqual(result.state, .playing)
        _ = await engine.stop()
        XCTAssertEqual(access.stops, 2)
    }

    func testStreamingPrerollIsBoundedAndPauseDoesNotReadTheWholeFile() async throws {
        let root = try fixtureDirectory()
        let url = try wave(in: root, silent: true, seconds: 30)
        let engine = NativeAudioEngine(volume: 0)
        _ = try await engine.load(ScopedAudioFile(url: url, root: root, access: RecordingAccess(root: root)))
        let initialFrames = await engine.decodedFrameCount
        let initialBuffers = await engine.queuedBufferCount
        XCTAssertEqual(initialFrames, AVAudioFramePosition(PCMFileReader.bufferFrames) * 3)
        XCTAssertEqual(initialBuffers, NativeAudioEngine.maximumQueuedBuffers)
        _ = try await engine.play()
        try await Task.sleep(for: .milliseconds(180))
        _ = await engine.pause()
        try await Task.sleep(for: .milliseconds(80))
        let frames = await engine.decodedFrameCount
        let count = await engine.queuedBufferCount
        XCTAssertLessThan(frames, 44_100 * 2)
        XCTAssertLessThanOrEqual(count, NativeAudioEngine.maximumQueuedBuffers)
        try await Task.sleep(for: .milliseconds(100))
        let still = await engine.decodedFrameCount
        XCTAssertEqual(still, frames)
        _ = await engine.unload()
    }

    func testOldFinalCallbacksCannotEndSeekStopOrReplacement() async throws {
        let root = try fixtureDirectory()
        let url = try wave(in: root, silent: true)
        let access = RecordingAccess(root: root)
        let engine = NativeAudioEngine(volume: 0)
        _ = try await engine.load(ScopedAudioFile(url: url, root: root, access: access))
        _ = try await engine.play()
        _ = try await engine.seek(to: 1.96)
        _ = try await engine.seek(to: 0.2)
        try await Task.sleep(for: .milliseconds(180))
        var result = await engine.snapshot()
        XCTAssertEqual(result.state, .playing)
        XCTAssertFalse(result.completedNaturally)
        XCTAssertLessThan(result.position, 1)
        _ = try await engine.seek(to: 1.96)
        _ = await engine.stop()
        try await Task.sleep(for: .milliseconds(120))
        result = await engine.snapshot()
        XCTAssertEqual(result.state, .stopped)
        XCTAssertFalse(result.completedNaturally)
        _ = try await engine.load(ScopedAudioFile(url: url, root: root, access: access))
        _ = try await engine.play()
        try await Task.sleep(for: .milliseconds(120))
        result = await engine.snapshot()
        XCTAssertEqual(result.state, .playing)
        XCTAssertFalse(result.completedNaturally)
        _ = await engine.unload()
        XCTAssertEqual(access.stops, 2)
    }

    func testSwitchingRatesAndChannelsRebuildsGraphAndReleasesOldLease() async throws {
        let engine = NativeAudioEngine(volume: 0)
        var accesses: [RecordingAccess] = []
        for (rate, channels) in [(44_100.0, UInt32(1)), (96_000.0, UInt32(2)), (48_000.0, UInt32(1))] {
            let root = try fixtureDirectory()
            let url = try wave(in: root, silent: true, sampleRate: rate, channels: channels)
            let access = RecordingAccess(root: root)
            accesses.append(access)
            let result = try await engine.load(ScopedAudioFile(url: url, root: root, access: access))
            XCTAssertEqual(result.duration, 2, accuracy: 0.01)
            _ = try await engine.play()
            try await Task.sleep(for: .milliseconds(80))
            let playing = await engine.snapshot()
            XCTAssertEqual(playing.state, .playing)
            XCTAssertGreaterThan(playing.position, 0.02)
            for previous in accesses.dropLast() { XCTAssertEqual(previous.stops, 1) }
        }
        _ = await engine.unload()
        for access in accesses { XCTAssertEqual(access.stops, 1) }
    }

    func testCancelledLoadDoesNotReplaceAudibleSession() async throws {
        let root = try fixtureDirectory()
        let url = try wave(in: root, silent: true)
        let old = RecordingAccess(root: root), cancelled = RecordingAccess(root: root)
        let engine = NativeAudioEngine(volume: 0)
        _ = try await engine.load(ScopedAudioFile(url: url, root: root, access: old))
        _ = try await engine.play()
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await engine.load(ScopedAudioFile(url: url, root: root, access: cancelled))
        }
        do { _ = try await operation.value; XCTFail("Cancelled load must fail") }
        catch { XCTAssertTrue(error is CancellationError) }
        let result = await engine.snapshot()
        XCTAssertEqual(result.state, .playing)
        XCTAssertEqual(old.stops, 0)
        XCTAssertEqual(cancelled.stops, 1)
        _ = await engine.unload()
        XCTAssertEqual(old.stops, 1)
    }

    func testReadFailureAfterPrerollStopsAndReleasesLease() async throws {
        let root = try fixtureDirectory()
        let url = try wave(in: root, silent: true, seconds: 30)
        let access = RecordingAccess(root: root)
        let engine = NativeAudioEngine(volume: 0)
        _ = try await engine.load(ScopedAudioFile(url: url, root: root, access: access))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0); try handle.close()
        _ = try await engine.play()
        let deadline = ContinuousClock.now + .seconds(4)
        var result = await engine.snapshot()
        while result.state == .playing && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            result = await engine.snapshot()
        }
        XCTAssertEqual(result.state, .failed)
        XCTAssertFalse(result.completedNaturally)
        XCTAssertEqual(access.stops, 1)
        _ = await engine.unload()
    }

    func testRepeatedPauseResumeKeepsClockContinuous() async throws {
        let root = try fixtureDirectory()
        let engine = NativeAudioEngine(volume: 0)
        _ = try await engine.load(ScopedAudioFile(url: wave(in: root, silent: true, seconds: 10), root: root, access: RecordingAccess(root: root)))
        _ = try await engine.play()
        var last: TimeInterval = 0
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(80))
            let paused = await engine.pause()
            XCTAssertGreaterThan(paused.position, last)
            try await Task.sleep(for: .milliseconds(60))
            let stable = await engine.snapshot()
            XCTAssertEqual(stable.position, paused.position, accuracy: 0.001)
            _ = try await engine.play()
            last = paused.position
        }
        _ = await engine.unload()
    }

    func testPlaybackFileAccessRejectsTraversalAndEscapingSymlinks() async throws {
        let base = try fixtureDirectory()
        let root = base.appending(path: "root")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let outside = base.appending(path: "outside.flac")
        try Data().write(to: outside)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "escape.flac"), withDestinationURL: outside)
        let access = RecordingAccess(root: root)
        let provider = PlaybackFileAccess(access: access)
        for path in ["../outside.flac", "/outside.flac", "escape.flac", "missing.flac"] {
            do {
                _ = try await provider.open(LibraryTrack(relativePath: path), bookmark: Data())
                XCTFail("Unsafe or missing file was accepted")
            } catch { XCTAssertEqual(error as? PlaybackError, .fileUnavailable) }
        }
        XCTAssertEqual(access.stops, 4)
    }

    func testPlaybackFileAccessRetainsGrantUntilLeaseIsReleased() async throws {
        let root = try fixtureDirectory()
        try Data().write(to: root.appending(path: "song.flac"))
        let access = RecordingAccess(root: root)
        let provider = PlaybackFileAccess(access: access)
        var file: ScopedAudioFile? = try await provider.open(LibraryTrack(relativePath: "song.flac"), bookmark: Data())
        XCTAssertEqual(file?.url.lastPathComponent, "song.flac")
        XCTAssertEqual(access.stops, 0)
        file = nil
        XCTAssertEqual(access.stops, 1)
    }
}

final class RecordingAccess: FolderAccessProviding, @unchecked Sendable {
    let root: URL
    private let lock = NSLock()
    private var stopCount = 0
    init(root: URL) { self.root = root }
    var stops: Int { lock.withLock { stopCount } }
    func createBookmark(for url: URL) throws -> Data { Data() }
    func resolveBookmark(_ data: Data) throws -> ResolvedFolder { ResolvedFolder(url: root, isStale: false) }
    func startAccess(to url: URL) -> Bool { true }
    func stopAccess(to url: URL) { lock.withLock { stopCount += 1 } }
}
