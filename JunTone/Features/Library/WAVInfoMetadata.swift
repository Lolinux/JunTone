import Foundation

/// AVFoundation may interpret UTF-8 RIFF INFO as a legacy code page. Read only
/// bounded INFO text, seeking past audio; native metadata remains the fallback.
enum WAVInfoMetadata {
    static let maximumInfoBytes = 1_048_576

    static func read(_ url: URL) throws -> [String: String] {
        let file = try FileHandle(forReadingFrom: url)
        defer {
            do { try file.close() }
            catch { AppLog.metadata.warning("Could not close WAV metadata reader") }
        }
        let length = try file.seekToEnd()
        try file.seek(toOffset: 0)
        let header = try exact(file, count: 12)
        guard header.prefix(4) == Data("RIFF".utf8), header.suffix(4) == Data("WAVE".utf8) else { return [:] }
        let end = UInt64(uint32(header, 4)) + 8
        guard end >= 12, end <= length else { throw CocoaError(.fileReadCorruptFile) }
        var position: UInt64 = 12
        var count = 0, infoBytes = 0
        var values: [String: String] = [:]
        var declaredCharset = false
        while position < end {
            try Task.checkCancellation()
            count += 1
            guard count <= 4096, end - position >= 8 else { throw CocoaError(.fileReadCorruptFile) }
            try file.seek(toOffset: position)
            let chunk = try exact(file, count: 8)
            let size = UInt64(uint32(chunk, 4)), start = position + 8
            guard size <= end - start else { throw CocoaError(.fileReadCorruptFile) }
            if chunk.prefix(4) == Data("CSET".utf8) { declaredCharset = true }
            if chunk.prefix(4) == Data("LIST".utf8), size >= 4 {
                let type = try exact(file, count: 4)
                if type == Data("INFO".utf8) {
                    guard size <= UInt64(maximumInfoBytes - infoBytes) else { throw CocoaError(.fileReadTooLarge) }
                    infoBytes += Int(size)
                    let data = try exact(file, count: Int(size) - 4)
                    try parse(data, into: &values)
                }
            }
            position = start + size + size % 2
            guard position <= end else { throw CocoaError(.fileReadCorruptFile) }
        }
        // A declared character set belongs to the native reader; never guess or
        // reinterpret its text as UTF-8, even when CSET appears after INFO.
        return declaredCharset ? [:] : values
    }

    private static func parse(_ data: Data, into values: inout [String: String]) throws {
        var position = 0
        let fields = ["INAM": "TITLE", "IART": "ARTIST", "IPRD": "ALBUM"]
        while position < data.count {
            try Task.checkCancellation()
            guard data.count - position >= 8 else { throw CocoaError(.fileReadCorruptFile) }
            let size = Int(uint32(data, position + 4)), start = position + 8
            guard size <= data.count - start else { throw CocoaError(.fileReadCorruptFile) }
            let key = String(data: data.subdata(in: position..<position + 4), encoding: .ascii)
            if let key, let field = fields[key], values[field] == nil {
                let raw = data.subdata(in: start..<start + size).prefix { $0 != 0 }
                if let text = String(data: raw, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    values[field] = text
                }
            }
            position = start + size + size % 2
            guard position <= data.count else { throw CocoaError(.fileReadCorruptFile) }
        }
    }

    private static func exact(_ file: FileHandle, count: Int) throws -> Data {
        guard let data = try file.read(upToCount: count), data.count == count else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    private static func uint32(_ data: Data, _ offset: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(data[offset + $1]) << ($1 * 8) }
    }
}
