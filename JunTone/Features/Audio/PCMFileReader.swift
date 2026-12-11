import AVFoundation

/// Actor-confined, bounded decoding. PCM buffers own their samples independently
/// of the file; close the decoder before releasing its security-scoped lease.
final class PCMFileReader {
    static let bufferFrames: AVAudioFrameCount = 16_384
    let sourceInfo: SupportedAudioFormat.Info
    let format: AVAudioFormat
    let length: AVAudioFramePosition
    private let startFrame: AVAudioFramePosition
    private let sourceLength: AVAudioFramePosition
    var duration: TimeInterval { Double(length) / format.sampleRate }
    private(set) var decodedFrames: AVAudioFramePosition = 0
    private var file: AVAudioFile?
    private var lease: ScopedAudioFile?
    private var tail: FLACTailRecovery.Tail?
    private var tailPosition: AVAudioFramePosition?

    init(_ lease: ScopedAudioFile) throws {
        let info = try SupportedAudioFormat.inspect(lease.url, includeTechnicalDetails: true)
        sourceInfo = info
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: lease.url, commonFormat: .pcmFormatFloat32, interleaved: false) }
        catch { throw PlaybackError.cannotDecode }
        let format = file.processingFormat
        guard file.length > 0, format.sampleRate.isFinite, format.sampleRate > 0,
              format.channelCount > 0, (Double(file.length) / format.sampleRate).isFinite else {
            throw PlaybackError.cannotDecode
        }
        let start: AVAudioFramePosition
        let end: AVAudioFramePosition
        if let cue = lease.cue {
            guard info.format == .flac, cue.isValid else { throw PlaybackError.cannotDecode }
            let first = (Double(cue.start) * format.sampleRate / CUETrack.framesPerSecond).rounded()
            guard first < Double(file.length) else { throw PlaybackError.cannotDecode }
            start = AVAudioFramePosition(first)
            if let boundary = cue.end {
                let next = (Double(boundary) * format.sampleRate / CUETrack.framesPerSecond).rounded()
                guard next > first, next < Double(file.length) else { throw PlaybackError.cannotDecode }
                end = AVAudioFramePosition(next)
            } else { end = file.length }
        } else {
            start = 0
            end = file.length
        }
        if start != 0 { file.framePosition = start }
        self.file = file
        self.lease = lease
        self.format = format
        startFrame = start
        sourceLength = file.length
        length = end - start
    }

    deinit { close() }

    var position: AVAudioFramePosition { (tailPosition ?? file?.framePosition ?? startFrame) - startFrame }

    func seek(to seconds: TimeInterval) throws -> AVAudioFramePosition {
        guard seconds.isFinite else { throw PlaybackError.invalidSeek }
        guard let file else { throw PlaybackError.cannotPlay }
        let frames = min(max(0, seconds * format.sampleRate), Double(length))
        // Compare before converting: Double(Int64.max) rounds outside Int64.
        let frame = seconds >= duration || frames >= Double(length) ? length : AVAudioFramePosition(frames.rounded(.down))
        file.framePosition = startFrame + frame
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
        let start = file.framePosition
        do {
            try file.read(into: buffer, frameCount: count)
            guard buffer.frameLength > 0 else { throw PlaybackError.cannotDecode }
        } catch {
            guard let lease else { throw PlaybackError.cannotPlay }
            tail = try FLACTailRecovery.read(lease.url, at: start, length: sourceLength, format: format)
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
