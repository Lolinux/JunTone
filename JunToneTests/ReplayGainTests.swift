import AVFoundation
import XCTest
@testable import JunTone

@MainActor final class ReplayGainTests: XCTestCase {
    func testTagParsingAndPeakLimit() throws {
        let tags = ReplayGainTags(["replaygain_track_gain": " +6.00 dB ", "REPLAYGAIN_TRACK_PEAK": "0.9",
                                   "REPLAYGAIN_ALBUM_GAIN": "-4.5", "REPLAYGAIN_ALBUM_PEAK": "1.1"])
        let track = try XCTUnwrap(tags.track)
        XCTAssertEqual(track.requested, 6)
        XCTAssertTrue(track.limited)
        XCTAssertEqual(Double(track.multiplier) * 0.9, 1, accuracy: 0.000001)
        XCTAssertEqual(tags.album?.decibels, -4.5)
        XCTAssertNil(ReplayGainTags(["REPLAYGAIN_TRACK_GAIN": "nan", "REPLAYGAIN_TRACK_PEAK": "1"]).track)
        XCTAssertNil(ReplayGainTags(["REPLAYGAIN_TRACK_GAIN": "8 dB", "REPLAYGAIN_TRACK_PEAK": "0"]).track)
        XCTAssertNil(ReplayGainTags(["REPLAYGAIN_ALBUM_GAIN": "8 dB"]).album)
    }

    func testGatesExcludeSilenceAndQuietBlocksAcrossAlbum() throws {
        let loud = LoudnessMeasurement(blocks: [0.1, 0.1], peak: 0.7)
        let quiet = LoudnessMeasurement(blocks: [0.00001, 0], peak: 0.95)
        let album = try XCTUnwrap(LoudnessMeasurement.combined([loud, quiet]))
        XCTAssertEqual(album.requested, -18 + 10 + 0.691, accuracy: 0.001)
        XCTAssertEqual(album.peak, 0.95)
        XCTAssertNil(LoudnessMeasurement.combined([.init(blocks: [0, 1e-10], peak: 0)]))
    }

    func testKWeightingCalibrationAcrossSampleRatesAndBuffers() throws {
        for rate in [44100.0, 48000, 192000] {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
            let meter = try LoudnessMeter(format: format)
            var position = 0
            while position < Int(rate) {
                let frames = min(4093, Int(rate) - position)
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
                buffer.frameLength = buffer.frameCapacity
                let samples = try XCTUnwrap(buffer.floatChannelData)
                for i in 0..<frames {
                    let value = Float(sin(2 * .pi * 1000 * Double(i + position) / rate) * 0.1)
                    samples[0][i] = value
                    samples[1][i] = value
                }
                try meter.append(buffer)
                position += frames
            }
            let result = meter.measurement
            XCTAssertEqual(result.blocks.count, 7)
            XCTAssertEqual(result.peak, 0.1, accuracy: 0.0001)
            XCTAssertEqual(try XCTUnwrap(LoudnessMeasurement.combined([result])).requested, 2, accuracy: 0.08)
        }
    }

    func testReadsReplayGainVorbisCommentsFromFLAC() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "gain.flac")
        try MetadataTestFixtures.writeFLAC(to: url, tags: ["REPLAYGAIN_TRACK_GAIN": "-4.65 dB",
            "REPLAYGAIN_TRACK_PEAK": "0.95", "REPLAYGAIN_ALBUM_GAIN": "-3.0 dB", "REPLAYGAIN_ALBUM_PEAK": "1"])
        let tags = try await ReplayGainTags.read(url)
        XCTAssertEqual(tags.track?.requested, -4.65)
        XCTAssertEqual(tags.album?.requested, -3)
    }
}
