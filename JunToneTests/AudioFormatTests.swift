import AVFoundation
import XCTest
@testable import JunTone

final class AudioFormatTests: XCTestCase {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }
    func testMixedCandidatesIgnoreHiddenLinksAndUnsupportedExtensions() async throws {
        let root = try directory(), nested = root.appending(path: "中文 & 空格")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let names = ["one.flac", "two.MP3", "three.WAV", "four.M4A"]
        for name in names + ["notes.txt", "other.aiff", "other.aac", "other.opus", ".hidden.mp3"] { try Data().write(to: nested.appending(path: name)) }
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link.wav"), withDestinationURL: nested.appending(path: "three.WAV"))
        let scan = try await AudioFolderScanner().scan(root)
        XCTAssertEqual(scan.audioCount, 4); XCTAssertEqual(scan.skippedItemCount, 0)
        XCTAssertEqual(Set(scan.tracks.map { URL(fileURLWithPath: $0.relativePath).lastPathComponent }), Set(names))
    }
    func testWAVPCM16And24HaveRealContainerAndExactDecodedFrameCounts() async throws {
        let root = try directory()
        for kind in [AudioFormatFixtures.Kind.wav16, .wav24] {
            let url = try await AudioFormatFixtures.write(kind, in: root)
            let info = try SupportedAudioFormat.inspect(url)
            XCTAssertEqual(info.format, .wav); XCTAssertEqual(info.codec, kAudioFormatLinearPCM)
            XCTAssertEqual(info.bits, kind == .wav16 ? 16 : 24)
            let tags = try await NativeTrackMetadataReader().read(lease(url))
            XCTAssertEqual(tags.title, AudioFormatFixtures.title); XCTAssertEqual(tags.artist, AudioFormatFixtures.artist)
            XCTAssertEqual(tags.album, AudioFormatFixtures.album); XCTAssertFalse(tags.hasReadWarning)
            try verifyFullDecode(url)
        }
    }
    func testM4AAACAndALACHaveDistinctCodecsAndReadableTagsAndCover() async throws {
        let root = try directory()
        for kind in [AudioFormatFixtures.Kind.aac, .alac] {
            let url = try await AudioFormatFixtures.write(kind, in: root)
            let info = try SupportedAudioFormat.inspect(url)
            XCTAssertEqual(info.format, .m4a)
            XCTAssertEqual(info.codec, kind == .aac ? kAudioFormatMPEG4AAC : kAudioFormatAppleLossless)
            let tags = try await NativeTrackMetadataReader().read(lease(url))
            XCTAssertEqual(tags.title, AudioFormatFixtures.title); XCTAssertEqual(tags.artist, AudioFormatFixtures.artist)
            XCTAssertEqual(tags.album, AudioFormatFixtures.album); XCTAssertNotNil(tags.artwork)
            try verifyFullDecode(url)
        }
    }
    func testMP3CBRAndVBRDecodeToEOFAndExposeID3TagsAndCover() async throws {
        let root = try directory()
        for kind in [AudioFormatFixtures.Kind.mp3CBR, .mp3VBR] {
            let url = try await AudioFormatFixtures.write(kind, in: root)
            XCTAssertEqual(try SupportedAudioFormat.inspect(url).codec, kAudioFormatMPEGLayer3)
            let tags = try await NativeTrackMetadataReader().read(lease(url))
            XCTAssertEqual(tags.title, AudioFormatFixtures.title); XCTAssertEqual(tags.artist, AudioFormatFixtures.artist)
            XCTAssertEqual(tags.album, AudioFormatFixtures.album); XCTAssertNotNil(tags.artwork)
            try verifyFullDecode(url)
        }
    }
    func testMislabelledContainersAndMalformedCandidatesAreRejected() async throws {
        let root = try directory(), wave = try await AudioFormatFixtures.write(.wav16, in: root)
        for ext in ["flac", "mp3", "m4a"] {
            let target = root.appending(path: "renamed.\(ext)"); try FileManager.default.copyItem(at: wave, to: target)
            XCTAssertThrowsError(try SupportedAudioFormat.inspect(target))
            XCTAssertThrowsError(try PCMFileReader(lease(target)))
        }
        for ext in ["wav", "flac", "mp3", "m4a"] {
            let target = root.appending(path: "bad.\(ext)"); try Data("not audio".utf8).write(to: target)
            XCTAssertThrowsError(try SupportedAudioFormat.inspect(target))
        }
    }
    func testTruncatedMP3ReportsReadFailureInsteadOfNaturalEOF() async throws {
        let root = try directory(), url = try await AudioFormatFixtures.write(.mp3CBR, in: root)
        let data = try Data(contentsOf: url)
        // Remove valid audio, not just the encoder's trailing padding.
        try data.prefix(data.count / 2).write(to: url)
        let reader = try PCMFileReader(lease(url))
        defer { reader.close() }
        XCTAssertThrowsError(try { while try reader.readNext() != nil { } }())
    }
    func testUntaggedFormatsUseFallbackWithoutPreventingPlayback() async throws {
        let root = try directory()
        for kind in [AudioFormatFixtures.Kind.wav16, .aac, .alac, .mp3CBR] {
            let url = try await AudioFormatFixtures.write(kind, in: root, tagged: false)
            let tags = try await NativeTrackMetadataReader().read(lease(url))
            XCTAssertNil(tags.title); XCTAssertNil(tags.artwork)
            XCTAssertEqual(tags.displayTitle(for: LibraryTrack(relativePath: url.lastPathComponent)), url.deletingPathExtension().lastPathComponent)
            try verifyFullDecode(url)
        }
    }
    func testWAVInfoSkipsAudioAndPreservesNativeFallbackForLegacyEncodingOrCSET() throws {
        let root = try directory(), url = root.appending(path: "info.wav")
        let info = chunk("LIST", Data("INFO".utf8) + chunk("INAM", Data("中文".utf8) + Data([0])))
        try riff(chunk("data", Data(repeating: 0, count: 262_144)) + info).write(to: url)
        XCTAssertEqual(try WAVInfoMetadata.read(url)["TITLE"], "中文")
        try riff(info + chunk("CSET", Data(repeating: 0, count: 8))).write(to: url)
        XCTAssertTrue(try WAVInfoMetadata.read(url).isEmpty)
        try riff(chunk("LIST", Data("INFO".utf8) + chunk("INAM", Data([0xE9, 0])))).write(to: url)
        XCTAssertTrue(try WAVInfoMetadata.read(url).isEmpty)
    }
    func testWAVInfoRejectsMalformedAndOversizedMetadata() throws {
        let root = try directory(), url = root.appending(path: "bad-info.wav")
        let invalid = Data("INAM".utf8) + littleEndian(100) + Data([1, 2])
        for payload in [Data("LIST".utf8) + littleEndian(100), chunk("LIST", Data("INFO".utf8) + invalid), chunk("LIST", Data("INFO".utf8) + Data(repeating: 0, count: WAVInfoMetadata.maximumInfoBytes))] {
            try riff(payload).write(to: url)
            XCTAssertThrowsError(try WAVInfoMetadata.read(url))
        }
    }
    func testWAVInfoHonorsCancellation() async throws {
        let root = try directory(), url = root.appending(path: "cancel.wav")
        try riff(chunk("data", Data([0, 0]))).write(to: url)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try WAVInfoMetadata.read(url)
        }
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch is CancellationError { }
    }
    private func littleEndian(_ n: Int) -> Data { var value = UInt32(n).littleEndian; return withUnsafeBytes(of: &value) { Data($0) } }
    private func chunk(_ id: String, _ data: Data) -> Data { Data(id.utf8) + littleEndian(data.count) + data + (data.count % 2 == 0 ? Data() : Data([0])) }
    private func riff(_ data: Data) -> Data { Data("RIFF".utf8) + littleEndian(data.count + 4) + Data("WAVE".utf8) + data }
    private func lease(_ url: URL) -> ScopedAudioFile { ScopedAudioFile(url: url, root: url.deletingLastPathComponent(), access: RecordingAccess(root: url.deletingLastPathComponent())) }
    private func verifyFullDecode(_ url: URL) throws {
        let reader = try PCMFileReader(lease(url))
        var frames: Int64 = 0
        while let buffer = try reader.readNext() {
            XCTAssertGreaterThan(buffer.frameLength, 0); XCTAssertLessThanOrEqual(buffer.frameLength, PCMFileReader.bufferFrames)
            frames += Int64(buffer.frameLength)
        }
        XCTAssertEqual(frames, reader.length); XCTAssertEqual(reader.position, reader.length)
        let expected = try reader.seek(to: min(0.1, reader.duration / 2))
        let buffer = try XCTUnwrap(reader.readNext()); XCTAssertEqual(reader.position, expected + Int64(buffer.frameLength))
        reader.close()
    }
}
