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

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    func testProcessorBypassPositiveGainPeakGuardAndRamp() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData)
        for c in 0..<2 {
            samples[c].initialize(repeating: c == 0 ? 0.25 : -0.25, count: 2048)
        }
        var processor = ReplayGainProcessor()
        processor.process(buffer)
        XCTAssertEqual(samples[0][0], 0.25)
        processor.target = 2
        processor.process(buffer)
        XCTAssertEqual(samples[0][0], 0.25)
        XCTAssertEqual(samples[1][480], -0.375, accuracy: 0.0001)
        XCTAssertEqual(samples[0][2047], 0.5)
        samples[0][0] = 0.8
        samples[1][0] = -0.8
        processor.process(buffer)
        XCTAssertEqual(samples[0][0], 1)
        XCTAssertEqual(samples[1][0], -1)
    }

    func testColdAnalysisWarmCacheAndFileInvalidation() async throws {
        let root = try temporaryRoot()
        let url = try await AudioFormatFixtures.write(.wav16, in: root, tagged: false)
        let file = ScopedAudioFile(url: url, root: root, access: RecordingAccess(root: root))
        let cache = LoudnessCache(directory: root.appending(path: "cache"))
        let job = ReplayGainAnalysis(track: LibraryTrack(relativePath: url.lastPathComponent), file: file,
                                     library: MusicLibrarySnapshot(), cache: cache)
        let bypass = try await job.resolve(.off, cachedOnly: false)
        let cold = try await job.resolve(.track, cachedOnly: true)
        XCTAssertNil(bypass)
        XCTAssertNil(cold)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.directory.path))
        let measured = try await job.resolve(.track, cachedOnly: false)
        XCTAssertEqual(measured?.source, .analysis)
        let warm = try await job.resolve(.album, cachedOnly: true)
        XCTAssertEqual(warm?.adjustment, measured?.adjustment)
        XCTAssertEqual(warm?.source, .cache)
        XCTAssertEqual(warm?.fallback, true)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
        let stale = try await job.resolve(.track, cachedOnly: true)
        XCTAssertNil(stale)
    }

    func testAlbumUsesSharedPeakExcludesOtherArtistsAndDoesNotSilentlySkipOfflineTracks() async throws {
        let root = try temporaryRoot()
        let access = RecordingAccess(root: root)
        let source = MusicFolder(id: "s", name: "test", bookmark: Data(), revision: "1", location: "", volumeID: nil,
                                 state: .available, trackCount: 3)
        var library = MusicLibrarySnapshot(folders: [source])
        let cache = LoudnessCache(directory: root.appending(path: "cache"))
        for number in 1...3 {
            let track = LibraryTrack(relativePath: "\(number).flac", sourceID: "s")
            let url = root.appending(path: track.relativePath)
            // Only the first song carries an album tag. Applying it to that
            // song alone would change the relative levels of the two tracks.
            let tags = number == 1 ? ["REPLAYGAIN_ALBUM_GAIN": "-6.00 dB", "REPLAYGAIN_ALBUM_PEAK": "1"] : [:]
            try MetadataTestFixtures.writeFLAC(to: url, tags: tags)
            library.tracks.append(track)
            library.metadata[track.id] = TrackMetadata(artist: "performer-\(number)", album: "title", albumArtist: number == 3 ? "other" : "shared")
            let file = ScopedAudioFile(url: url, root: root, access: access)
            let fingerprint = try XCTUnwrap(LibraryFileFingerprint.read(url))
            cache.write(.init(blocks: [Double(number) * 0.0001], peak: Double(number) * 0.4), for: file, fingerprint: fingerprint)
        }
        func request(_ index: Int) -> ReplayGainAnalysis {
            let track = library.tracks[index]
            let file = ScopedAudioFile(url: root.appending(path: track.relativePath), root: root, access: access)
            return ReplayGainAnalysis(track: track, file: file, library: library, files: PlaybackFileAccess(access: access), cache: cache)
        }
        let one = try await request(0).resolve(.album, cachedOnly: false)
        let two = try await request(1).resolve(.album, cachedOnly: false)
        XCTAssertEqual(one, two)
        XCTAssertEqual(one?.source, .cache)
        XCTAssertEqual(one?.adjustment.peak, 0.8)
        XCTAssertEqual(one?.adjustment.limited, true)
        library.excludedIDs = [library.tracks[1].id]
        let single = try await request(0).resolve(.album, cachedOnly: false)
        XCTAssertEqual(single?.source, .tag)
        XCTAssertEqual(single?.adjustment.decibels, -6)
        library.excludedIDs = []
        library.folders[0].state = .offline
        do {
            _ = try await request(0).resolve(.album, cachedOnly: false)
            XCTFail("Incomplete album used partial measurements")
        } catch PlaybackError.sourceUnavailable {}
    }

    func testCueSegmentsHaveSeparateCacheEntriesAndIgnoreWholeTrackTags() async throws {
        let root = try temporaryRoot()
        let url = root.appending(path: "disc.flac")
        try MetadataTestFixtures.writeFLAC(to: url, tags: ["REPLAYGAIN_TRACK_GAIN": "-3 dB", "REPLAYGAIN_TRACK_PEAK": "1"])
        let cache = LoudnessCache(directory: root.appending(path: "cache"))
        let fingerprint = try XCTUnwrap(LibraryFileFingerprint.read(url))
        let access = RecordingAccess(root: root)
        func segment(_ start: Int64) -> ScopedAudioFile {
            let cue = CUETrack(audioPath: "disc.flac", number: 1, start: start, end: nil, sourceDuration: 0.25,
                               title: nil, artist: nil, album: nil, albumArtist: nil)
            return ScopedAudioFile(url: url, root: root, access: access, cue: cue)
        }
        let file = segment(0)
        cache.write(.init(blocks: [0.1], peak: 0.6), for: file, fingerprint: fingerprint)
        XCTAssertNil(cache.read(segment(5), fingerprint: fingerprint))
        let job = ReplayGainAnalysis(track: LibraryTrack(relativePath: "disc.cue/track-1", cue: file.cue),
                                     file: file, library: MusicLibrarySnapshot(), cache: cache)
        let result = try await job.resolve(.track, cachedOnly: true)
        XCTAssertEqual(result?.source, .cache)
    }

    func testStaleFileCannotChangeGainAfterReplacementAndPreferencesPersist() async throws {
        let root = try temporaryRoot()
        let url = try await AudioFormatFixtures.write(.wav16, in: root)
        let access = RecordingAccess(root: root)
        let first = ScopedAudioFile(url: url, root: root, access: access)
        let next = ScopedAudioFile(url: url, root: root, access: access)
        let engine = NativeAudioEngine(volume: 0)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ReplayGainModel(engine: engine, defaults: defaults, cache: LoudnessCache(directory: root)) { MusicLibrarySnapshot() }
        XCTAssertEqual(model.mode, .off)
        model.select(.track)
        let restored = ReplayGainModel(engine: engine, defaults: defaults) { MusicLibrarySnapshot() }
        XCTAssertEqual(restored.mode, .track)
        let gain = try XCTUnwrap(ReplayGainAdjustment(requested: -6, peak: 1))
        _ = try await engine.load(first, gain: gain)
        model.activate(LibraryTrack(relativePath: url.lastPathComponent), file: first, initial: nil)
        model.select(.album)
        model.clear()
        _ = try await engine.load(next)
        await engine.applyReplayGain(gain, for: first)
        let current = await engine.gainProcessor
        XCTAssertEqual(model.status, .idle)
        XCTAssertEqual(current.target, 1)
        XCTAssertEqual(current.current, 1)
        _ = await engine.stop()
    }
}
