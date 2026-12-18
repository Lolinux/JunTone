import Foundation
import CoreFoundation

struct LyricLine: Equatable, Sendable, Identifiable {
    let id: Int
    let time: TimeInterval?
    let text: String
}

struct LyricsDocument: Equatable, Sendable {
    let lines: [LyricLine]
    // Build both presentations once at parse time. Playback always uses the full timeline.
    private let compact: [LyricLine]
    private let expanded: [LyricLine]

    private init(lines: [LyricLine], paragraphs: [LyricLine]? = nil) {
        self.lines = lines
        compact = paragraphs == nil ? lines.filter { !$0.text.isEmpty } : lines
        expanded = paragraphs ?? lines
    }

    func displayLines(hideBlanks: Bool) -> [LyricLine] { hideBlanks ? compact : expanded }

    func displayID(at time: TimeInterval, hideBlanks: Bool) -> Int? {
        guard let index = activeIndex(at: time) else { return nil }
        let line = lines[index]
        return hideBlanks && line.text.isEmpty ? nil : line.id
    }

    var isTimed: Bool { lines.first?.time != nil }

    func activeIndex(at time: TimeInterval) -> Int? {
        activeIndex(at: time, in: lines)
    }

    /// Menu bar lyrics hold the last readable line through timestamped blanks.
    func menuBarLine(at time: TimeInterval) -> String? {
        guard isTimed else { return compact.first?.text }
        guard let index = activeIndex(at: time, in: compact) else { return nil }
        return compact[index].text
    }

    func desktopLines(at time: TimeInterval) -> (current: String, next: String) {
        let active = isTimed ? activeIndex(at: time, in: compact) : compact.indices.first
        guard let active else { return ("", "") }
        func caption(at index: Int) -> String {
            guard compact.indices.contains(index) else { return "" }
            return compact[index].text.split(whereSeparator: \.isNewline).joined(separator: " ")
        }
        return (caption(at: active), caption(at: active + 1))
    }

    private func activeIndex(at time: TimeInterval, in timeline: [LyricLine]) -> Int? {
        guard isTimed, time.isFinite, time >= 0 else { return nil }
        // A seek rounds down to an audio frame. Compare at LRC precision on both sides.
        let milliseconds = (time * 1000).rounded()
        var lower = 0, upper = timeline.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if (timeline[middle].time! * 1000).rounded() <= milliseconds { lower = middle + 1 } else { upper = middle }
        }
        return lower == 0 ? nil : lower - 1
    }

    static let maximumBytes = 1_048_576
    static func parse(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw LyricsError.tooLarge }
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let encoding: String.Encoding = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) ? .utf16 : .utf8
        guard let text = String(data: data, encoding: encoding) ?? String(data: data, encoding: gb) else { throw LyricsError.encoding }
        let timestamp = try NSRegularExpression(pattern: #"\[(\d{1,4}):([0-5]\d)(?:\.(\d{1,3}))?\]"#)
        let offsetTag = try NSRegularExpression(pattern: #"(?im)^\[offset:([+-]?\d{1,8})\]\s*$"#)
        let clean = text.replacingOccurrences(of: "\u{FEFF}", with: "")
        let whole = clean as NSString
        var offset = 0.0
        for match in offsetTag.matches(in: clean, range: NSRange(location: 0, length: whole.length)) {
            offset = (Double(whole.substring(with: match.range(at: 1))) ?? 0) / 1000
        }
        var timed: [(Double, String, Int)] = [], plain: [LyricLine] = [], paragraphs: [LyricLine] = []
        var gap = 0
        for raw in clean.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines) {
            try Task.checkCancellation()
            let row = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let s = row as NSString
            var cursor = 0
            var times: [Double] = []
            while let match = timestamp.firstMatch(in: row, options: [.anchored], range: NSRange(location: cursor, length: s.length - cursor)) {
                try Task.checkCancellation()
                guard timed.count + times.count < 20_000 else { throw LyricsError.tooLarge }
                let fraction = match.range(at: 3).location == NSNotFound ? 0 : Double("0." + s.substring(with: match.range(at: 3)))!
                times.append(Double(s.substring(with: match.range(at: 1)))! * 60 + Double(s.substring(with: match.range(at: 2)))! + fraction)
                cursor = NSMaxRange(match.range)
            }
            let remainder = s.substring(from: cursor)
            if !times.isEmpty {
                for time in times { timed.append((max(0, time - offset), remainder.trimmingCharacters(in: .whitespaces), timed.count)) }
                guard timed.count <= 20_000 else { throw LyricsError.tooLarge }
            } else if remainder.isEmpty {
                if !plain.isEmpty { gap += 1 }
            } else if !remainder.hasPrefix("[") {
                guard paragraphs.count + gap < 20_000 else { throw LyricsError.tooLarge }
                for _ in 0..<gap { paragraphs.append(LyricLine(id: paragraphs.count, time: nil, text: "")) }
                gap = 0
                let line = LyricLine(id: paragraphs.count, time: nil, text: remainder)
                paragraphs.append(line)
                plain.append(line)
            }
        }
        if timed.isEmpty {
            guard !plain.isEmpty else { throw LyricsError.empty }
            return Self(lines: plain, paragraphs: paragraphs)
        }
        timed.sort { $0.0 == $1.0 ? $0.2 < $1.2 : $0.0 < $1.0 }
        var lines: [LyricLine] = []
        for (time, text, _) in timed {
            if let previous = lines.last, previous.time == time {
                lines[lines.count - 1] = LyricLine(id: previous.id, time: time, text: [previous.text, text].filter { !$0.isEmpty }.joined(separator: "\n"))
            } else { lines.append(LyricLine(id: lines.count, time: time, text: text)) }
        }
        return Self(lines: lines)
    }
}

enum LyricsError: LocalizedError {
    case tooLarge, encoding, empty, access, unavailable, invalidPath, scanLimit, settings, ambiguousSidecar
    var errorDescription: String? {
        switch self {
        case .tooLarge: "歌词内容过大，暂时无法显示。"
        case .encoding: "无法识别歌词编码，请将文件保存为 UTF-8 后重试。"
        case .empty: "这个文件没有可显示的歌词。"
        case .access: "无法访问歌词位置，请重新选择文件或歌词文件夹。"
        case .unavailable: "歌词文件不存在或无法读取，请检查位置或重新关联。"
        case .invalidPath: "请选择有效的 LRC 文件，符号链接不受支持。"
        case .scanLimit: "歌词目录项目过多，请选择更具体的文件夹。"
        case .settings: "无法读取歌词设置，请检查应用数据；原设置已保留。"
        case .ambiguousSidecar: "歌曲旁有多个同名歌词文件，请手动选择要使用的版本。"
        }
    }
}
