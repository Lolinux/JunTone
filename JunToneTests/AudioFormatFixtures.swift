import AVFoundation
import XCTest

/// Runtime-generated signals only; no encoded audio is checked into the repo.
/// LAME is an optional developer fixture encoder, never an application dependency.
enum AudioFormatFixtures {
    enum Kind: String, CaseIterable {
        case flac, wav16, wav24, aac, alac, mp3CBR, mp3VBR
        var ext: String {
            switch self { case .flac: "flac"; case .wav16, .wav24: "wav"; case .aac, .alac: "m4a"; case .mp3CBR, .mp3VBR: "mp3" }
        }
    }
    static let title = "生成歌曲 中文"
    static let artist = "测试艺术家"
    static let album = "格式验收"

    static func write(_ kind: Kind, in root: URL, tagged: Bool = true, frames: AVAudioFrameCount = 132_300, displayTitle: String? = nil) async throws -> URL {
        let title = displayTitle ?? Self.title
        let url = root.appending(path: "\(kind.rawValue) 中文 & 空格.\(kind.ext)")
        if kind == .mp3CBR || kind == .mp3VBR {
            guard let encoder = ["/opt/homebrew/bin/lame", "/usr/local/bin/lame"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                throw XCTSkip("MP3 signal generation needs optional developer tool LAME; no MP3 result claimed")
            }
            let input = root.appending(path: "\(kind.rawValue)-input.wav")
            try signal(input, codec: kAudioFormatLinearPCM, bits: 16, frames: frames)
            var arguments = ["--silent"] + (kind == .mp3CBR ? ["--cbr", "-b", "160"] : ["-V", "2"])
            if tagged {
                let art = root.appending(path: "cover.png"); try MetadataTestFixtures.image().write(to: art)
                arguments += ["--add-id3v2", "--id3v2-utf16", "--tt", title, "--ta", artist, "--tl", album, "--ti", art.path]
            }
            let process = Process(); process.executableURL = URL(fileURLWithPath: encoder)
            process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "en_US.UTF-8", "LANG": "en_US.UTF-8"]) { _, value in value }
            process.arguments = arguments + [input.path, url.path]
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            try process.run(); process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.removeItem(at: input)
            return url
        }
        if kind == .flac {
            try MetadataTestFixtures.writeFLAC(to: url, tags: tagged ? ["TITLE": title, "ARTIST": artist, "ALBUM": album] : [:], artwork: tagged ? MetadataTestFixtures.image() : nil)
            return url
        }
        let codec: AudioFormatID = kind == .aac ? kAudioFormatMPEG4AAC : kind == .alac ? kAudioFormatAppleLossless : kAudioFormatLinearPCM
        let initial = tagged && (kind == .aac || kind == .alac) ? root.appending(path: "\(kind.rawValue)-input.m4a") : url
        try signal(initial, codec: codec, bits: kind == .wav16 ? 16 : 24, frames: frames)
        if tagged && kind.ext == "m4a" {
            let session = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: initial), presetName: AVAssetExportPresetPassthrough))
            var items: [AVMetadataItem] = []
            for (identifier, value) in [(AVMetadataIdentifier.iTunesMetadataSongName, title), (.iTunesMetadataArtist, artist), (.iTunesMetadataAlbum, album)] {
                let item = AVMutableMetadataItem(); item.identifier = identifier; item.value = value as NSString; items.append(item)
            }
            let cover = AVMutableMetadataItem(); cover.identifier = .iTunesMetadataCoverArt
            cover.value = try MetadataTestFixtures.image() as NSData; items.append(cover)
            session.metadata = items
            try await session.export(to: url, as: .m4a)
            try FileManager.default.removeItem(at: initial)
        } else if tagged && kind.ext == "wav" {
            try waveTags(url, title: title)
        }
        return url
    }

    private static func signal(_ url: URL, codec: AudioFormatID, bits: Int, frames: AVAudioFrameCount) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) {
            let t = Double(i) / 44100
            buffer.floatChannelData![0][i] = Float((sin(t * 440 * 2 * .pi) + sin(t * t * 1800 * 2 * .pi)) * 0.07)
        }
        var settings: [String: Any] = [AVFormatIDKey: codec, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1]
        if codec == kAudioFormatLinearPCM {
            settings[AVLinearPCMBitDepthKey] = bits; settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = false; settings[AVLinearPCMIsNonInterleaved] = false
        } else if codec == kAudioFormatAppleLossless { settings[AVEncoderBitDepthHintKey] = bits }
        else { settings[AVEncoderBitRateKey] = 128_000 }
        let output = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try output.write(from: buffer)
    }

    private static func waveTags(_ url: URL, title: String) throws {
        var data = try Data(contentsOf: url), info = Data("INFO".utf8)
        func le(_ value: Int) -> Data { var n = UInt32(value).littleEndian; return withUnsafeBytes(of: &n) { Data($0) } }
        for (key, text) in [("INAM", title), ("IART", artist), ("IPRD", album)] {
            let value = Data(text.utf8) + Data([0])
            info.append(Data(key.utf8)); info.append(le(value.count)); info.append(value)
            if value.count % 2 != 0 { info.append(0) }
        }
        data.append(Data("LIST".utf8)); data.append(le(info.count)); data.append(info)
        if info.count % 2 != 0 { data.append(0) }
        data.replaceSubrange(4..<8, with: le(data.count - 8)); try data.write(to: url)
    }
}
