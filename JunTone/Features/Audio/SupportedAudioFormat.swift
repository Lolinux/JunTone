import AudioToolbox
import Foundation

/// Extension selects candidates; Audio File Services verifies their actual
/// container and codec before metadata is trusted or decoding starts.
enum SupportedAudioFormat: String, CaseIterable, Sendable {
    case flac, mp3, wav, m4a

    static func candidate(_ url: URL) -> Self? { Self(rawValue: url.pathExtension.lowercased()) }

    struct Info: Equatable, Sendable {
        let format: SupportedAudioFormat
        let codec: AudioFormatID
        let sampleRate: Double
        let channels: UInt32
        let bits: UInt32
        var bitRate: UInt32?

        var codecName: String {
            switch format {
            case .flac: "FLAC"
            case .wav: "WAV · PCM"
            case .mp3: "MP3"
            case .m4a: codec == kAudioFormatAppleLossless ? "M4A · ALAC" : "M4A · AAC"
            }
        }

        static func rateLabel(_ rate: Double) -> String {
            guard rate.isFinite, rate > 0 else { return "—" }
            let value = (rate / 1000).formatted(.number.locale(Locale(identifier: "en_US_POSIX")).precision(.fractionLength(0...3)))
            return value + " kHz"
        }

        var sampleRateText: String { Self.rateLabel(sampleRate) }
        var depthText: String? { bits > 0 ? "\(bits) 位" : nil }
        var bitRateText: String? {
            guard let bitRate, bitRate > 0 else { return nil }
            return "\(Int((Double(bitRate) / 1000).rounded())) kbps"
        }
        var channelText: String {
            switch channels {
            case 1: "单声道"
            case 2: "立体声"
            default: "\(channels) 声道"
            }
        }
    }

    static func inspect(_ url: URL, includeTechnicalDetails: Bool = false) throws -> Info {
        try Task.checkCancellation()
        guard let expected = candidate(url) else { throw PlaybackError.cannotDecode }
        var opened: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &opened) == noErr, let file = opened else {
            throw PlaybackError.cannotDecode
        }
        defer { if AudioFileClose(file) != noErr { AppLog.audio.error("Audio format inspection handle close failed") } }
        var container: AudioFileTypeID = 0
        var stream = AudioStreamBasicDescription()
        try property(file, kAudioFilePropertyFileFormat, &container)
        try property(file, kAudioFilePropertyDataFormat, &stream)
        guard expected.accepts(container: container, codec: stream.mFormatID),
              stream.mSampleRate.isFinite, stream.mSampleRate > 0, stream.mChannelsPerFrame > 0 else {
            throw PlaybackError.cannotDecode
        }
        try Task.checkCancellation()
        var bitRate: UInt32?
        if includeTechnicalDetails {
            var rate: UInt32 = 0
            if (try? property(file, kAudioFilePropertyBitRate, &rate)) != nil, rate > 0 {
                bitRate = rate
            } else {
                var bytes: UInt64 = 0
                var duration: Double = 0
                if (try? property(file, kAudioFilePropertyAudioDataByteCount, &bytes)) != nil,
                   (try? property(file, kAudioFilePropertyEstimatedDuration, &duration)) != nil, duration > 0 {
                    bitRate = UInt32(exactly: (Double(bytes) * 8 / duration).rounded())
                }
            }
        }
        var bits = stream.mBitsPerChannel
        if includeTechnicalDetails, bits == 0, [kAudioFormatFLAC, kAudioFormatAppleLossless].contains(stream.mFormatID) {
            // Compressed streams can report zero bits per channel. Never use the
            // Float32 processing format as the source recording's bit depth.
            var depth: Int32 = 0
            if (try? property(file, kAudioFilePropertySourceBitDepth, &depth)) != nil, (1...64).contains(depth) {
                bits = UInt32(depth)
            }
        }
        return Info(format: expected, codec: stream.mFormatID, sampleRate: stream.mSampleRate,
                    channels: stream.mChannelsPerFrame, bits: bits, bitRate: bitRate)
    }

    private func accepts(container: AudioFileTypeID, codec: AudioFormatID) -> Bool {
        switch self {
        case .flac: container == kAudioFileFLACType && codec == kAudioFormatFLAC
        case .mp3: container == kAudioFileMP3Type && codec == kAudioFormatMPEGLayer3
        case .wav: container == kAudioFileWAVEType && codec == kAudioFormatLinearPCM
        case .m4a:
            [kAudioFileM4AType, kAudioFileMPEG4Type].contains(container) &&
            [kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatAppleLossless].contains(codec)
        }
    }

    private static func property<T>(_ file: AudioFileID, _ key: AudioFilePropertyID, _ value: inout T) throws {
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { AudioFileGetProperty(file, key, &size, $0.baseAddress!) }
        guard status == noErr, size == MemoryLayout<T>.size else { throw PlaybackError.cannotDecode }
    }
}
