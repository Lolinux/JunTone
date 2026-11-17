import AVFoundation

/// Actor-confined, bounded decoding. PCM buffers own their samples independently
/// of the file; close the decoder before releasing its security-scoped lease.
final class PCMFileReader {
    static let bufferFrames: AVAudioFrameCount = 16_384
    let format: AVAudioFormat
    let length: AVAudioFramePosition
    var duration: TimeInterval { Double(length) / format.sampleRate }
    private(set) var decodedFrames: AVAudioFramePosition = 0
    private var file: AVAudioFile?
    private var lease: ScopedAudioFile?
    private var tail: FLACTailRecovery.Tail?
    private var tailPosition: AVAudioFramePosition?

    init(_ lease: ScopedAudioFile) throws {
        _ = try SupportedAudioFormat.inspect(lease.url)
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: lease.url, commonFormat: .pcmFormatFloat32, interleaved: false) }
        catch { throw PlaybackError.cannotDecode }
        let format = file.processingFormat
        guard file.length > 0, format.sampleRate.isFinite, format.sampleRate > 0,
              format.channelCount > 0, (Double(file.length) / format.sampleRate).isFinite else {
            throw PlaybackError.cannotDecode
        }
        self.file = file
        self.lease = lease
        self.format = format
        length = file.length
    }

    deinit { close() }

    var position: AVAudioFramePosition { tailPosition ?? file?.framePosition ?? 0 }

    func seek(to seconds: TimeInterval) throws -> AVAudioFramePosition {
        guard seconds.isFinite else { throw PlaybackError.invalidSeek }
        guard let file else { throw PlaybackError.cannotPlay }
        let frames = min(max(0, seconds * format.sampleRate), Double(length))
        // Compare before converting: Double(Int64.max) rounds outside Int64.
        let frame = frames >= Double(length) ? length : AVAudioFramePosition(frames.rounded(.down))
        file.framePosition = frame
        tail = nil; tailPosition = nil
        return frame
    }

    func readNext() throws -> AVAudioPCMBuffer? {
        guard let file else { throw PlaybackError.cannotPlay }
        let remaining = length - position
        guard remaining > 0 else { return nil }
        if let tail, let position = tailPosition {
            let count = AVAudioFrameCount(min(remaining, AVAudioFramePosition(Self.bufferFrames)))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { throw PlaybackError.cannotDecode }
            let offset = Int(position - tail.startFrame)
            for channel in 0..<Int(format.channelCount) {
                guard let input = tail.buffer.floatChannelData?[channel], let output = buffer.floatChannelData?[channel] else { throw PlaybackError.cannotDecode }
                output.update(from: input.advanced(by: offset), count: Int(count))
            }
            buffer.frameLength = count
            tailPosition = position + AVAudioFramePosition(count)
            decodedFrames += AVAudioFramePosition(count)
            return buffer
        }
        let count = AVAudioFrameCount(min(remaining, AVAudioFramePosition(Self.bufferFrames)))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { throw PlaybackError.cannotDecode }
        let start = position
        do {
            try file.read(into: buffer, frameCount: count)
            guard buffer.frameLength > 0 else { throw PlaybackError.cannotDecode }
        } catch {
            guard let lease else { throw PlaybackError.cannotPlay }
            tail = try FLACTailRecovery.read(lease.url, at: start, length: length, format: format)
            tailPosition = start
            return try readNext()
        }
        // A valid unaligned seek can produce a short first read. Only zero
        // frames before the advertised end indicates unexpected EOF.
        decodedFrames += AVAudioFramePosition(buffer.frameLength)
        return buffer
    }

    func close() {
        tail = nil; tailPosition = nil
        file = nil
        lease = nil
    }
}
