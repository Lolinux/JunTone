import Foundation
import Observation

struct EditableLyric: Equatable, Identifiable, Sendable {
    let id: Int
    let milliseconds: Int?
    var text: String

    static func timestamp(_ ms: Int) -> String {
        String(format: "%02d:%02d.%03d", ms / 60000, (ms / 1000) % 60, ms % 1000)
    }
}

enum LyricEditError: LocalizedError {
    case empty, invalidLine(Int), timeRange, existing, write, association

    var errorDescription: String? {
        switch self {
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

    func encoded() throws -> Data {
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
    }

    let isTimed: Bool
    private(set) var rows: [EditableLyric]
    private(set) var offset = 0
    private var past: [Change] = []
    private var future: [Change] = []
    private var nextID: Int
    private var typing: Int?

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    var isDirty: Bool { canUndo }

    init(document: LyricsDocument) {
        isTimed = document.isTimed
        let source = document.displayLines(hideBlanks: false)
        rows = source.enumerated().map { index, line in
            EditableLyric(id: index, milliseconds: line.time.map { Int(($0 * 1000).rounded()) }, text: line.text)
        }
        nextID = source.count
    }

    func timeLabel(for row: EditableLyric) -> String {
        guard let time = row.milliseconds else { return "" }
        return EditableLyric.timestamp(max(0, time + offset))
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
        if !isTimed { time = nil }
        else if index == 0 { time = 0 }
        else {
            let previous = rows[index - 1].milliseconds ?? 0
            let next = rows.indices.contains(index) ? rows[index].milliseconds : nil
            time = next.map { previous + ($0 - previous) / 2 } ?? (previous + 2000)
        }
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
        }
    }
}
