import MediaPlayer
import CoreAudio
import AudioToolbox
import XCTest
@testable import JunTone

@MainActor final class AudioOutputTests: XCTestCase {
    let speakers = OutputDevice(id: 1, uid: "built-in", name: "Output", rate: 48000)
    let phones = OutputDevice(id: 2, uid: "phones", name: "Output", rate: 44100)

    func testDefaultFollowsSystemButExplicitSelectionNeverFallsBack() {
        var devices = OutputInventory(devices: [speakers, phones], defaultID: 1)
        XCTAssertEqual(devices.resolve(nil), speakers)
        XCTAssertEqual(devices.resolve("phones"), phones)
        devices.defaultID = 2
        XCTAssertEqual(devices.resolve(nil), phones)
        devices.devices = [speakers]
        XCTAssertNil(devices.resolve("phones"))
        XCTAssertNil(devices.resolve(nil))
        devices.devices = [OutputDevice(id: 5, uid: "phones", name: "Renamed", rate: 96000)]
        XCTAssertEqual(devices.resolve("phones")?.id, 5)
    }

    func testPreferenceUsesStableIdentityAndCanBeCleared() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = OutputPreferences(defaults: defaults)
        preferences.uid = phones.uid
        XCTAssertEqual(OutputPreferences(defaults: defaults).uid, "phones")
        preferences.uid = nil
        XCTAssertNil(OutputPreferences(defaults: defaults).uid)
    }

    func testSourceLabelsDoNotInventLossyBitDepth() {
        let aac = SupportedAudioFormat.Info(format: .m4a, codec: kAudioFormatMPEG4AAC, sampleRate: 44100, channels: 2, bits: 0)
        XCTAssertEqual(aac.codecName, "M4A · AAC")
        XCTAssertEqual(aac.sampleRateText, "44.1 kHz")
        XCTAssertNil(aac.depthText)
        XCTAssertNil(aac.bitRateText)
        let wav = SupportedAudioFormat.Info(format: .wav, codec: kAudioFormatLinearPCM, sampleRate: 192000, channels: 2, bits: 24, bitRate: 9216000)
        XCTAssertEqual(wav.sampleRateText, "192 kHz")
        XCTAssertEqual(wav.depthText, "24 位")
        XCTAssertEqual(wav.bitRateText, "9216 kbps")
    }

    func testRemoteTransportRespectsStateAndQueueBounds() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        XCTAssertFalse(SystemPlaybackAction.play.perform(on: model))
        let tracks = ["a.wav", "b.wav"].map { LibraryTrack(relativePath: $0) }
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        XCTAssertFalse(SystemPlaybackAction.previous.perform(on: model))
        XCTAssertFalse(SystemPlaybackAction.play.perform(on: model))
        XCTAssertTrue(SystemPlaybackAction.pause.perform(on: model))
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .paused)
        XCTAssertFalse(SystemPlaybackAction.pause.perform(on: model))
        XCTAssertFalse(SystemPlaybackAction.seek(.nan).perform(on: model))
        XCTAssertTrue(SystemPlaybackAction.seek(16).perform(on: model))
        try await settle(model)
        XCTAssertEqual(model.snapshot.position, 16)
        XCTAssertTrue(SystemPlaybackAction.toggle.perform(on: model))
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing)
        XCTAssertTrue(SystemPlaybackAction.next.perform(on: model))
        try await settle(model)
        XCTAssertEqual(model.selectedTrack, tracks[1])
        XCTAssertFalse(SystemPlaybackAction.next.perform(on: model))
        XCTAssertTrue(SystemPlaybackAction.previous.perform(on: model))
        try await settle(model)
        XCTAssertEqual(model.selectedTrack, tracks[0])
        model.reset()
        try await settle(model)
    }

    private func settle(_ model: PlaybackModel) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while (model.isLoading || model.isCommandRunning) && .now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(model.isLoading || model.isCommandRunning)
    }
}

extension AudioOutputTests {
    func testFLACSourceDepthAndBitRateAreFromTheFile() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try await AudioFormatFixtures.write(.flac, in: root)
        let access = RecordingAccess(root: root)
        let info = try await PlaybackFileAccess(access: access).inspect(LibraryTrack(relativePath: url.lastPathComponent), bookmark: Data())
        // The encoder can ignore its depth hint. Cross-check the actual
        // STREAMINFO field instead of assuming a particular OS encoder.
        let header = try Data(contentsOf: url).prefix(42)
        XCTAssertEqual(header.prefix(4), Data("fLaC".utf8))
        let encodedDepth = 1 + UInt32(header[20] & 1) * 16 + UInt32(header[21] >> 4)
        XCTAssertGreaterThan(encodedDepth, 0)
        XCTAssertEqual(info.bits, encodedDepth)
        XCTAssertGreaterThan(info.bitRate ?? 0, 0)
        XCTAssertEqual(access.stops, 1)
    }

    func testDeviceLossPreservesPausedPositionAndRequiresExplicitResume() async throws {
        guard let device = try OutputInventory.read().resolve(nil) else { throw XCTSkip("No system output available") }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try await AudioFormatFixtures.write(.wav24, in: root)
        let access = RecordingAccess(root: root)
        let engine = NativeAudioEngine(volume: 0, managedOutput: true)
        try await engine.changeOutput(to: device, resume: false)
        let loaded = try await engine.load(ScopedAudioFile(url: url, root: root, access: access))
        XCTAssertEqual(loaded.outputID, device.id)
        XCTAssertEqual(loaded.sourceInfo?.bits, 24)
        _ = try await engine.seek(to: 1)
        _ = try await engine.play()
        try await Task.sleep(for: .milliseconds(100))
        // Starting an audio graph can create a private default-device aggregate.
        let outputs = try OutputInventory.read().devices
        XCTAssertTrue(outputs.contains { $0.uid == device.uid })
        for output in outputs where try AudioHardwareDevice(id: output.id).classID == kAudioAggregateDeviceClassID {
            let composition = try AudioHardwareAggregateDevice(id: output.id).composition
            XCTAssertNotEqual(composition[kAudioAggregateDeviceIsPrivateKey] as? Bool, true)
        }
        try await engine.changeOutput(to: nil, resume: false)
        let lost = await engine.snapshot()
        XCTAssertTrue(lost.outputInterrupted)
        XCTAssertNil(lost.outputID)
        XCTAssertEqual(lost.state, .paused)
        XCTAssertGreaterThanOrEqual(lost.position, 1)
        do { _ = try await engine.play(); XCTFail("Missing output must not start playback") }
        catch { XCTAssertEqual(error as? PlaybackError, .outputUnavailable) }
        try await engine.changeOutput(to: device, resume: false)
        let restored = await engine.snapshot()
        XCTAssertEqual(restored.position, lost.position, accuracy: 0.001)
        XCTAssertEqual(restored.state, .paused)
        XCTAssertFalse(restored.completedNaturally)
        let resumed = try await engine.play()
        XCTAssertFalse(resumed.outputInterrupted)
        XCTAssertEqual(resumed.volume, 0)
        XCTAssertEqual(resumed.state, .playing)
        _ = await engine.stop()
        XCTAssertEqual(access.stops, 1)
    }
}

extension AudioOutputTests {
    func testNowPlayingFollowsPauseSeekTrackChangeAndReset() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        let library = MusicLibraryModel(service: MusicLibraryService(index: SQLiteLibraryIndex(), metadata: TrackMetadataService()))
        let bridge = SystemPlayback(model: model, library: library)
        defer { bridge.close() }
        let center = MPNowPlayingInfoCenter.default()
        let commands = MPRemoteCommandCenter.shared()
        let tracks = ["First.wav", "Second.wav"].map { LibraryTrack(relativePath: $0) }
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        await Task.yield()
        XCTAssertEqual(center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "First")
        XCTAssertEqual(center.playbackState, .playing)
        XCTAssertFalse(commands.previousTrackCommand.isEnabled)
        XCTAssertTrue(commands.nextTrackCommand.isEnabled)
        model.togglePlayback()
        try await settle(model)
        model.seek(to: 12.5)
        try await settle(model)
        await Task.yield()
        XCTAssertEqual(center.playbackState, .paused)
        XCTAssertEqual(center.nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double, 12.5)
        model.next()
        try await settle(model)
        await Task.yield()
        XCTAssertEqual(center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Second")
        XCTAssertTrue(commands.previousTrackCommand.isEnabled)
        XCTAssertFalse(commands.nextTrackCommand.isEnabled)
        model.reset()
        try await settle(model)
        await Task.yield()
        XCTAssertNil(center.nowPlayingInfo)
        XCTAssertEqual(center.playbackState, .stopped)
    }
}

extension AudioOutputTests {
    func testNowPlayingArtworkCanBeRequestedOffMainQueue() async throws {
        let data = try MetadataTestFixtures.image(width: 48, height: 48)
        let loaded = await Task.detached {
            SystemPlayback.artwork(data)?.image(at: CGSize(width: 48, height: 48))?.size.width
        }.value
        XCTAssertEqual(loaded, 48)
        XCTAssertNil(SystemPlayback.artwork(Data()))
    }
}
