import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import JunTone

enum MetadataTestFixtures {
    static func image(width: Int = 1024, height: Int = 512) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    static func writeFLAC(to url: URL, tags: [String: String], artwork: Data? = nil) throws {
        try writeAudio(to: url)
        let encoded = try Data(contentsOf: url)
        XCTAssertEqual(encoded.prefix(4), Data("fLaC".utf8))
        var cursor = 4
        var blocks: [(UInt8, Data)] = []
        while true {
            guard cursor + 4 <= encoded.count else { throw CocoaError(.fileReadCorruptFile) }
            let kind = encoded[cursor] & 0x7f
            let last = encoded[cursor] & 0x80 != 0
            let length = Int(encoded[cursor + 1]) << 16 | Int(encoded[cursor + 2]) << 8 | Int(encoded[cursor + 3])
            cursor += 4
            guard cursor + length <= encoded.count else { throw CocoaError(.fileReadCorruptFile) }
            if kind != 4 && kind != 6 { blocks.append((kind, Data(encoded[cursor..<cursor + length]))) }
            cursor += length
            if last { break }
        }
        // RFC 9639: Vorbis comment lengths are little endian; picture fields are big endian.
        var comments = Data()
        let vendor = Data("JunTone Tests".utf8)
        comments.append(integer: vendor.count, littleEndian: true)
        comments.append(vendor)
        comments.append(integer: tags.count, littleEndian: true)
        for key in tags.keys.sorted() {
            let entry = Data("\(key)=\(tags[key] ?? "")".utf8)
            comments.append(integer: entry.count, littleEndian: true)
            comments.append(entry)
        }
        blocks.append((4, comments))
        if let artwork {
            var picture = Data()
            picture.append(integer: 3)
            let mime = Data("image/png".utf8)
            picture.append(integer: mime.count); picture.append(mime)
            picture.append(integer: 0) // Empty description.
            for field in [1024, 512, 32, 0, artwork.count] { picture.append(integer: field) }
            picture.append(artwork)
            blocks.append((6, picture))
        }
        var output = Data("fLaC".utf8)
        for (index, block) in blocks.enumerated() {
            let length = block.1.count
            output.append(block.0 | (index == blocks.count - 1 ? 0x80 : 0))
            output.append(UInt8((length >> 16) & 0xff))
            output.append(UInt8((length >> 8) & 0xff))
            output.append(UInt8(length & 0xff))
            output.append(block.1)
        }
        output.append(encoded[cursor...])
        try output.write(to: url)
    }

    private static func writeAudio(to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 11025))
        buffer.frameLength = buffer.frameCapacity
        let channel = try XCTUnwrap(buffer.floatChannelData)[0]
        for index in 0..<Int(buffer.frameLength) { channel[index] = Float(sin(Double(index) * 440 * 2 * .pi / 44100) * 0.1) }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatFLAC,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitDepthHintKey: 16
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }
}

private extension Data {
    mutating func append(integer: Int, littleEndian: Bool = false) {
        let shifts = littleEndian ? [0, 8, 16, 24] : [24, 16, 8, 0]
        for shift in shifts { append(UInt8((integer >> shift) & 0xff)) }
    }
}
