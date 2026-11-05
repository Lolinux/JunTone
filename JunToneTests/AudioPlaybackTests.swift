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

    private func wave(in directory: URL) throws -> URL {
        let url = directory.appending(path: "中文 测试.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88200))
        buffer.frameLength = buffer.frameCapacity
        let channel = try XCTUnwrap(buffer.floatChannelData)[0]
        for i in 0..<Int(buffer.frameLength) { channel[i] = Float(sin(Double(i) * 440 * 2 * .pi / 44100) * 0.1) }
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
        XCTAssertEqual(result.position, result.duration)
        let replay = try await engine.play()
        XCTAssertEqual(replay.state, .playing)
        XCTAssertLessThan(replay.position, 0.2)
        _ = await engine.stop()
    }

    func testSeekClampsAndRejectsNonFiniteValues() async throws {
        let root = try fixtureDirectory()
        let engine = NativeAudioEngine(volume: 0)
        _ = try await engine.load(ScopedAudioFile(url: wave(in: root), root: root, access: RecordingAccess(root: root)))
        let beginning = try await engine.seek(to: -100)
        XCTAssertEqual(beginning.position, 0)
        let end = try await engine.seek(to: 100)
        XCTAssertEqual(end.state, .ended)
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
