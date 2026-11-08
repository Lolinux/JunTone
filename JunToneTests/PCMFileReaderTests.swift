import AVFoundation
import XCTest
@testable import JunTone

final class PCMFileReaderTests: XCTestCase {
    private func fixture(frames: AVAudioFrameCount = 88_200) throws -> (URL, RecordingAccess) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "pcm.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for index in 0..<Int(frames) { samples[index] = Float(index % 100) / 100 }
        let output = try AVAudioFile(forWriting: url, settings: format.settings)
        try output.write(from: buffer)
        return (url, RecordingAccess(root: root))
    }

    func testChunksAreBoundedAndOnlyRealEOFReturnsNil() throws {
        let (url, access) = try fixture()
        let reader = try PCMFileReader(ScopedAudioFile(url: url, root: url.deletingLastPathComponent(), access: access))
        XCTAssertEqual(reader.decodedFrames, 0)
        var count: AVAudioFramePosition = 0
        while let buffer = try reader.readNext() {
            XCTAssertGreaterThan(buffer.frameLength, 0)
            XCTAssertLessThanOrEqual(buffer.frameLength, PCMFileReader.bufferFrames)
            count += AVAudioFramePosition(buffer.frameLength)
        }
        XCTAssertEqual(count, reader.length)
        XCTAssertEqual(reader.decodedFrames, reader.length)
        XCTAssertNil(try reader.readNext())
        reader.close()
        XCTAssertEqual(access.stops, 1)
    }

    func testSeekAfterEOFReadsTheRequestedSamples() throws {
        let (url, access) = try fixture()
        let reader = try PCMFileReader(ScopedAudioFile(url: url, root: url.deletingLastPathComponent(), access: access))
        while try reader.readNext() != nil {}
        XCTAssertEqual(try reader.seek(to: 1), 44_100)
        let buffer = try XCTUnwrap(reader.readNext())
        XCTAssertEqual(buffer.floatChannelData?[0][0] ?? -1, 0, accuracy: 0.0001)
        XCTAssertEqual(reader.position, 44_100 + AVAudioFramePosition(buffer.frameLength))
        XCTAssertEqual(try reader.seek(to: -10), 0)
        XCTAssertEqual(try reader.seek(to: 10), reader.length)
        XCTAssertNil(try reader.readNext())
        for value in [Double.nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try reader.seek(to: value)) { XCTAssertEqual($0 as? PlaybackError, .invalidSeek) }
        }
    }

    func testCloseReleasesLeaseOnceAndFurtherReadsFail() throws {
        let (url, access) = try fixture()
        let reader = try PCMFileReader(ScopedAudioFile(url: url, root: url.deletingLastPathComponent(), access: access))
        reader.close(); reader.close()
        XCTAssertEqual(access.stops, 1)
        XCTAssertThrowsError(try reader.readNext()) { XCTAssertEqual($0 as? PlaybackError, .cannotPlay) }
    }

    func testTruncationIsNotReportedAsNaturalEOF() throws {
        let (url, access) = try fixture()
        let reader = try PCMFileReader(ScopedAudioFile(url: url, root: url.deletingLastPathComponent(), access: access))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0); try handle.close()
        XCTAssertThrowsError(try reader.readNext()) { XCTAssertEqual($0 as? PlaybackError, .cannotDecode) }
    }

    private func flacWithFooter() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "footer.flac")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 11_008))
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<2 {
            for index in 0..<Int(buffer.frameLength) {
                buffer.floatChannelData![channel][index] = Float(index % 100) / 100
            }
        }
        // Close the encoder before appending non-audio footer bytes.
        do {
            let output = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 24
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            try output.write(from: buffer)
        }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0x5a, count: 30))
        try handle.close()
        return url
    }

    func testFLACFooterRecoveryPreservesExactFinalSamplesAndRejectsWrongRange() throws {
        let url = try flacWithFooter()
        let file = try AVAudioFile(forReading: url)
        let tail = try FLACTailRecovery.read(url, at: file.length - 1, length: file.length, format: file.processingFormat)
        XCTAssertEqual(tail.startFrame + Int64(tail.buffer.frameLength), file.length)
        for channel in 0..<2 {
            for index in 0..<Int(tail.buffer.frameLength) {
                let expected = Float((Int(tail.startFrame) + index) % 100) / 100
                XCTAssertEqual(tail.buffer.floatChannelData![channel][index], expected, accuracy: 0.000001)
            }
        }
        XCTAssertThrowsError(try FLACTailRecovery.read(url, at: 0, length: file.length, format: file.processingFormat))
        XCTAssertThrowsError(try FLACTailRecovery.read(url, at: file.length - 1, length: file.length + 1, format: file.processingFormat))
    }

    func testFLACFooterReaderCanSeekInsideTailAndReachExactEOF() throws {
        let url = try flacWithFooter()
        let reader = try PCMFileReader(ScopedAudioFile(url: url, root: url.deletingLastPathComponent(), access: RecordingAccess(root: url.deletingLastPathComponent())))
        var frames: Int64 = 0
        while let buffer = try reader.readNext() { frames += Int64(buffer.frameLength) }
        XCTAssertEqual(frames, 11_008)
        let target: Int64 = 10_500
        XCTAssertEqual(try reader.seek(to: Double(target) / 48_000), target)
        let buffer = try XCTUnwrap(reader.readNext())
        XCTAssertEqual(buffer.floatChannelData![0][0], Float(target % 100) / 100, accuracy: 0.000001)
        XCTAssertEqual(Int64(buffer.frameLength), 11_008 - target)
        XCTAssertNil(try reader.readNext())
    }

    func testFLACCorruptTailCRCIsRejected() throws {
        let url = try flacWithFooter()
        let file = try AVAudioFile(forReading: url)
        var data = try Data(contentsOf: url)
        data[data.count - 31] ^= 1 // Final frame CRC, before the 30-byte footer.
        try data.write(to: url)
        XCTAssertThrowsError(try FLACTailRecovery.read(url, at: file.length - 1, length: file.length, format: file.processingFormat)) {
            XCTAssertEqual($0 as? PlaybackError, .cannotDecode)
        }
    }

    func testFLACFooterNativePlaybackCompletesAndReplays() async throws {
        let url = try flacWithFooter()
        let engine = NativeAudioEngine(volume: 0)
        _ = try await engine.load(ScopedAudioFile(url: url, root: url.deletingLastPathComponent(), access: RecordingAccess(root: url.deletingLastPathComponent())))
        _ = try await engine.play()
        let deadline = ContinuousClock.now + .seconds(3)
        var result = await engine.snapshot()
        while result.state == .playing && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            result = await engine.snapshot()
        }
        XCTAssertEqual(result.state, .ended)
        XCTAssertTrue(result.completedNaturally)
        let replay = try await engine.play()
        XCTAssertEqual(replay.state, .playing)
        _ = await engine.stop()
    }
}
