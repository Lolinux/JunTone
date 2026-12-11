import Foundation
import Observation

struct EditableLyric: Equatable, Identifiable, Sendable {
    let id: Int
    var milliseconds: Int?
    var text: String

    static func timestamp(_ ms: Int) -> String {
        String(format: "%02d:%02d.%03d", ms / 60000, (ms / 1000) % 60, ms % 1000)
    }
}

enum LyricEditError: LocalizedError {
    case invalidTime, emptyPaste, incomplete(Int), reversed(Int)
    case empty, invalidLine(Int), timeRange, existing, write, association

    var errorDescription: String? {
        switch self {
        case .invalidTime: "请输入分:秒或分:秒.毫秒，例如 01:23.450。"
        case .emptyPaste: "请先复制要粘贴的歌词正文。"
        case .incomplete(let line): "第 \(line) 行尚未标记时间。"
        case .reversed(let line): "第 \(line) 行早于上一行，请调整时间。"
        case .empty: "请至少保留一行歌词正文。"
        case .invalidLine(let number): "第 \(number) 行的文字会被识别为歌词标签或时间码，请修改后再保存。"
        case .timeRange: "时间超出 LRC 支持的范围，请调低延后时间。"
        case .existing: "这个位置已有文件。为保留原版，请换一个文件名。"
        case .write: "无法写入 LRC，请选择可写入的位置。"
        case .association: "LRC 已保存，但关联未完成。原关联已保留，可在歌词菜单中手动选择新文件。"
        }
    }
}

/// Immutable value passed to the lyrics service. Original timestamps already include any source offset.
struct LyricExport: Sendable {
    let rows: [EditableLyric]
    let shift: Int

    var timingIssue: (id: Int, error: LyricEditError)? {
        guard rows.contains(where: { $0.milliseconds != nil }) else { return nil }
        var previous = 0
        for (index, row) in rows.enumerated() {
            guard let time = row.milliseconds else {
                if row.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                return (row.id, .incomplete(index + 1))
            }
            let value = max(0, time + shift)
            if value >= 600_000_000 { return (row.id, .timeRange) }
            if value < previous { return (row.id, .reversed(index + 1)) }
            previous = value
        }
        return nil
    }

    func encoded() throws -> Data {
        if let issue = timingIssue { throw issue.error }
        var data = Data()
        var hasText = false
        var count = 0
        let tag = try NSRegularExpression(pattern: #"^\[\d{1,4}:[0-5]\d(?:\.\d{1,3})?\]"#)
        for (index, row) in rows.enumerated() {
            try Task.checkCancellation()
            var stamp = ""
            if let time = row.milliseconds {
                let adjusted = max(0, time + shift)
                guard adjusted < 600_000_000 else { throw LyricEditError.timeRange }
                stamp = "[" + EditableLyric.timestamp(adjusted) + "]"
            }
            guard row.text.utf8.count <= LyricsDocument.maximumBytes else { throw LyricsError.tooLarge }
            for part in row.text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines) {
                let text = part.trimmingCharacters(in: .whitespaces)
                if text.hasPrefix("[") && (stamp.isEmpty || tag.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil) {
                    throw LyricEditError.invalidLine(index + 1)
                }
                hasText = hasText || !text.isEmpty
                count += 1
                data.append(contentsOf: (stamp + text + "\n").utf8)
                guard count <= 20_000, data.count <= LyricsDocument.maximumBytes else { throw LyricsError.tooLarge }
            }
        }
        guard hasText else { throw LyricEditError.empty }
        return data
    }
}

@MainActor @Observable
final class LyricDraft {
    private enum Change {
        case text(Int, String, String)
        case insert(Int, EditableLyric)
        case remove(Int, EditableLyric)
        case offset(Int, Int)
        case time(Int, Int?, Int?)
        case paste(Int, [EditableLyric], [EditableLyric])
    }

    var isTimed: Bool { rows.contains { $0.milliseconds != nil } }
    private(set) var rows: [EditableLyric]
    private(set) var offset = 0
    private var past: [Change] = []
    private var future: [Change] = []
    private var nextID: Int
    private var typing: Int?

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    var isDirty: Bool { canUndo }

    init(document: LyricsDocument?) {
        let source = document?.displayLines(hideBlanks: false) ?? [LyricLine(id: 0, time: nil, text: "")]
        rows = source.enumerated().map { index, line in
            EditableLyric(id: index, milliseconds: line.time.map { Int(($0 * 1000).rounded()) }, text: line.text)
        }
        nextID = source.count
    }

    func timeLabel(for row: EditableLyric) -> String {
        guard let time = row.milliseconds else { return "" }
        return EditableLyric.timestamp(max(0, time + offset))
    }

    func setTime(_ text: String, for id: Int) throws {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { setMilliseconds(nil, for: id); return }
        guard let match = value.wholeMatch(of: /([0-9]{1,4}):([0-5][0-9])(?:\.([0-9]{1,3}))?/),
              let minutes = Int(match.1), let seconds = Int(match.2) else { throw LyricEditError.invalidTime }
        let fraction = Int((String(match.3 ?? "") + "000").prefix(3)) ?? 0
        setMilliseconds(minutes * 60_000 + seconds * 1000 + fraction, for: id)
    }

    func nudge(_ id: Int, by delta: Int) {
        guard let time = rows.first(where: { $0.id == id })?.milliseconds else { return }
        setMilliseconds(min(599_999_999, max(0, max(0, time + offset) + delta)), for: id)
    }

    /// Store the time relative to the global adjustment so the displayed time matches the clock.
    private func setMilliseconds(_ value: Int?, for id: Int) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let base = value.map { $0 - offset }
        if rows[index].milliseconds != base { record(.time(index, rows[index].milliseconds, base)) }
    }

    @discardableResult func mark(_ id: Int, at position: TimeInterval) -> Int? {
        guard position.isFinite, position >= 0, position < 600_000,
              let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
        setMilliseconds(Int((position * 1000).rounded()), for: id)
        return rows.dropFirst(index + 1).first?.id
    }

    /// An explicit paste inserts after the selection. A multiline field edit replaces that row.
    @discardableResult func paste(_ text: String, after id: Int?, replacing: Bool = false) throws -> Int {
        guard text.utf8.count <= LyricsDocument.maximumBytes else { throw LyricsError.tooLarge }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LyricEditError.emptyPaste }
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)
        if lines.last == "" { lines.removeLast() }
        let selected = id.flatMap { key in rows.firstIndex { $0.id == key } }
        let replace = selected.map { replacing || (rows.count == 1 && rows[$0].text.isEmpty && !isTimed) } ?? false
        let index = selected.map { replace ? $0 : $0 + 1 } ?? rows.count
        let old = replace ? [rows[index]] : []
        guard rows.count + lines.count - old.count <= 20_000 else { throw LyricsError.tooLarge }
        let inserted = lines.enumerated().map { number, line -> EditableLyric in
            if number == 0, var first = old.first { first.text = line; return first }
            defer { nextID += 1 }
            return EditableLyric(id: nextID, milliseconds: nil, text: line)
        }
        record(.paste(index, old, inserted))
        return inserted[0].id
    }

    func endTyping() { typing = nil }

    func replace(_ id: Int, with text: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }), rows[index].text != text else { return }
        var previous = rows[index].text
        if typing == id, case .text(index, let initial, _) = past.last {
            previous = initial
            past.removeLast()
        }
        rows[index].text = text
        if text != previous { past.append(.text(index, previous, text)) }
        typing = id
        future.removeAll()
    }

    @discardableResult func insert(after id: Int?) -> Int? {
        guard rows.count < 20_000 else { return nil }
        let index = id.flatMap { key in rows.firstIndex { $0.id == key }.map { $0 + 1 } } ?? rows.count
        let time: Int?
        if index > 0, let previous = rows[index - 1].milliseconds {
            let next = rows.indices.contains(index) ? rows[index].milliseconds : nil
            time = next.map { previous + ($0 - previous) / 2 } ?? (index == rows.count ? previous + 2000 : nil)
        } else { time = nil }
        let row = EditableLyric(id: nextID, milliseconds: time, text: "")
        nextID += 1
        record(.insert(index, row))
        return row.id
    }

    func remove(_ id: Int) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        record(.remove(index, rows[index]))
    }

    func shift(by delta: Int) {
        guard isTimed else { return }
        let next = min(30_000, max(-30_000, offset + delta))
        if offset != next { record(.offset(offset, next)) }
    }

    func export() -> LyricExport { LyricExport(rows: rows, shift: offset) }

    private func record(_ change: Change) {
        future.removeAll()
        apply(change, forward: true)
        past.append(change)
    }

    func undo() {
        guard let change = past.popLast() else { return }
        apply(change, forward: false)
        future.append(change)
    }

    func redo() {
        guard let change = future.popLast() else { return }
        apply(change, forward: true)
        past.append(change)
    }

    private func apply(_ change: Change, forward: Bool) {
        typing = nil
        switch change {
        case let .text(index, old, new): rows[index].text = forward ? new : old
        case let .insert(index, row):
            if forward { rows.insert(row, at: index) } else { rows.remove(at: index) }
        case let .remove(index, row):
            if forward { rows.remove(at: index) } else { rows.insert(row, at: index) }
        case let .offset(old, new): offset = forward ? new : old
        case let .time(index, old, new): rows[index].milliseconds = forward ? new : old
        case let .paste(index, old, new):
            let count = forward ? old.count : new.count
            rows.replaceSubrange(index..<(index + count), with: forward ? new : old)
        }
    }
}
