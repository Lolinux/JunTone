import AVFoundation
import AudioToolbox

/// Some valid FLACs carry bytes after the final frame. AudioFile can index that
/// packet as empty. Recover only the final, CRC-valid frame with an exact PCM
/// length; never turn arbitrary decode errors into successful EOF.
enum FLACTailRecovery {
    struct Tail {
        let startFrame: AVAudioFramePosition
        let buffer: AVAudioPCMBuffer
    }

    static func read(_ url: URL, at frame: AVAudioFramePosition, length: AVAudioFramePosition,
                     format: AVAudioFormat) throws -> Tail {
        try Task.checkCancellation()
        var opened: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &opened) == noErr, let file = opened else {
            throw PlaybackError.cannotDecode
        }
        defer { if AudioFileClose(file) != noErr { AppLog.audio.error("FLAC tail handle close failed") } }
        var source = AudioStreamBasicDescription()
        try property(file, kAudioFilePropertyDataFormat, &source)
        guard source.mFormatID == kAudioFormatFLAC, (16...65_535).contains(source.mFramesPerPacket),
              source.mSampleRate == format.sampleRate, source.mChannelsPerFrame == format.channelCount else {
            throw PlaybackError.cannotDecode
        }
        var table = AudioFilePacketTableInfo()
        var count: UInt64 = 0
        var maximum: UInt32 = 0
        try property(file, kAudioFilePropertyPacketTableInfo, &table)
        try property(file, kAudioFilePropertyAudioDataPacketCount, &count)
        try property(file, kAudioFilePropertyMaximumPacketSize, &maximum)
        guard table.mNumberValidFrames == length, table.mPrimingFrames == 0,
              count > 0, count <= UInt64(Int64.max), maximum > 0, maximum <= 8 * 1024 * 1024 else {
            throw PlaybackError.cannotDecode
        }
        let (start, overflow) = Int64(count - 1).multipliedReportingOverflow(by: Int64(source.mFramesPerPacket))
        guard !overflow, start <= frame, frame < length, length - start > 0,
              length - start <= Int64(source.mFramesPerPacket) else { throw PlaybackError.cannotDecode }
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: Int(maximum), alignment: 16)
        defer { scratch.deallocate() }
        var bytes = maximum, packets: UInt32 = 1
        var description = AudioStreamPacketDescription()
        guard AudioFileReadPacketData(file, false, &bytes, &description, Int64(count - 1), &packets, scratch) == noErr,
              packets == 1 else { throw PlaybackError.cannotDecode }
        let data: Data
        if bytes > 0 { data = Data(bytes: scratch, count: Int(bytes)) }
        else {
            var dataOffset: Int64 = 0
            try property(file, kAudioFilePropertyDataOffset, &dataOffset)
            var offset = dataOffset
            if count > 1 {
                var translation = AudioBytePacketTranslation(mByte: 0, mPacket: Int64(count - 2), mByteOffsetInPacket: 0, mFlags: [])
                try property(file, kAudioFilePropertyPacketToByte, &translation)
                guard translation.mFlags.rawValue == 0 else { throw PlaybackError.cannotDecode }
                bytes = maximum; packets = 1
                guard AudioFileReadPacketData(file, false, &bytes, &description, Int64(count - 2), &packets, scratch) == noErr,
                      packets == 1, bytes > 0 else { throw PlaybackError.cannotDecode }
                let (base, a) = dataOffset.addingReportingOverflow(translation.mByte)
                let (end, b) = base.addingReportingOverflow(Int64(bytes))
                guard !a, !b else { throw PlaybackError.cannotDecode }
                offset = end
            }
            guard offset >= 0 else { throw PlaybackError.cannotDecode }
            let handle = try FileHandle(forReadingFrom: url)
            defer { do { try handle.close() } catch { AppLog.audio.error("FLAC tail source close failed") } }
            let end = try handle.seekToEnd()
            guard UInt64(offset) < end, end - UInt64(offset) <= UInt64(maximum) else { throw PlaybackError.cannotDecode }
            try handle.seek(toOffset: UInt64(offset))
            guard let tail = try handle.read(upToCount: Int(end - UInt64(offset))), tail.count == Int(end - UInt64(offset)) else {
                throw PlaybackError.cannotDecode
            }
            data = tail
        }
        guard data.count > 4, data[0] == 0xff, data[1] & 0xfc == 0xf8 else { throw PlaybackError.cannotDecode }
        var cookieSize: UInt32 = 0
        guard AudioFileGetPropertyInfo(file, kAudioFilePropertyMagicCookieData, &cookieSize, nil) == noErr,
              cookieSize > 0, cookieSize <= 65_536 else { throw PlaybackError.cannotDecode }
        var cookie = Data(count: Int(cookieSize))
        let cookieStatus = cookie.withUnsafeMutableBytes { AudioFileGetProperty(file, kAudioFilePropertyMagicCookieData, &cookieSize, $0.baseAddress!) }
        guard cookieStatus == noErr else { throw PlaybackError.cannotDecode }
        var crc: UInt16 = 0, candidates = 0
        for (index, byte) in data.enumerated() {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc &<< 1) ^ 0x8005 : crc &<< 1 }
            if index > 10 && crc == 0 {
                candidates += 1
                guard candidates <= 32 else { throw PlaybackError.cannotDecode }
                try Task.checkCancellation()
                if let buffer = decode(Data(data.prefix(index + 1)), source: source, format: format,
                                       cookie: cookie, expected: AVAudioFrameCount(length - start)) {
                    AppLog.audio.info("Validated FLAC tail recovered: frames=\(buffer.frameLength)")
                    return Tail(startFrame: start, buffer: buffer)
                }
            }
        }
        throw PlaybackError.cannotDecode
    }

    private static func property<T>(_ file: AudioFileID, _ key: AudioFilePropertyID, _ value: inout T) throws {
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { AudioFileGetProperty(file, key, &size, $0.baseAddress!) }
        guard status == noErr else { throw PlaybackError.cannotDecode }
    }

    private static func decode(_ packet: Data, source: AudioStreamBasicDescription, format: AVAudioFormat,
                               cookie: Data, expected: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        var source = source, client = format.streamDescription.pointee
        var opened: AudioConverterRef?
        guard AudioConverterNew(&source, &client, &opened) == noErr, let converter = opened else { return nil }
        defer { if AudioConverterDispose(converter) != noErr { AppLog.audio.error("FLAC tail converter close failed") } }
        let configured = cookie.withUnsafeBytes { AudioConverterSetProperty(converter, kAudioConverterDecompressionMagicCookie, UInt32(cookie.count), $0.baseAddress!) }
        guard configured == noErr,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: source.mFramesPerPacket) else { return nil }
        buffer.frameLength = buffer.frameCapacity
        let input = Packet(packet, channels: source.mChannelsPerFrame)
        var frames = buffer.frameCapacity
        let status = AudioConverterFillComplexBuffer(converter, inputCallback, Unmanaged.passUnretained(input).toOpaque(), &frames, buffer.mutableAudioBufferList, nil)
        guard status == noErr, frames == expected else { return nil }
        buffer.frameLength = frames
        return buffer
    }

    private static var inputCallback: AudioConverterComplexInputDataProc {
        { _, count, data, descriptions, context in
            guard let context else { return kAudio_ParamError }
            let packet = Unmanaged<Packet>.fromOpaque(context).takeUnretainedValue()
            if packet.delivered {
                count.pointee = 0
                data.pointee.mBuffers.mDataByteSize = 0
                data.pointee.mBuffers.mData = nil
                return noErr
            }
            packet.delivered = true; count.pointee = 1
            data.pointee.mNumberBuffers = 1
            data.pointee.mBuffers = AudioBuffer(mNumberChannels: packet.channels, mDataByteSize: packet.count, mData: packet.bytes)
            descriptions?.pointee = packet.description
            return noErr
        }
    }

    private final class Packet {
        let bytes: UnsafeMutableRawPointer
        let description: UnsafeMutablePointer<AudioStreamPacketDescription>
        let channels: UInt32
        let count: UInt32
        var delivered = false
        init(_ data: Data, channels: UInt32) {
            self.channels = channels; count = UInt32(data.count)
            bytes = .allocate(byteCount: data.count, alignment: 16)
            data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
            description = .allocate(capacity: 1)
            description.initialize(to: AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(data.count)))
        }
        deinit { description.deinitialize(count: 1); description.deallocate(); bytes.deallocate() }
    }
}
