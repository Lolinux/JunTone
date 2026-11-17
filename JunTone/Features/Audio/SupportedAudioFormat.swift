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
    }

    static func inspect(_ url: URL) throws -> Info {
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
        return Info(format: expected, codec: stream.mFormatID, sampleRate: stream.mSampleRate,
                    channels: stream.mChannelsPerFrame, bits: stream.mBitsPerChannel)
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
