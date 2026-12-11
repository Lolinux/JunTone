import XCTest
@testable import JunTone

@MainActor
final class LyricEditingTests: XCTestCase {
    private func draft(_ text: String) throws -> LyricDraft {
        LyricDraft(document: try LyricsDocument.parse(Data(text.utf8)))
    }

    func testEditInsertDeleteCalibrateAndUndoReturnToOriginal() throws {
        let draft = try draft("[00:01.125]甲\n[00:02.375]乙")
        let original = draft.rows
        let id = original[0].id
        draft.replace(id, with: "改")
        draft.replace(id, with: "改字")
        let added = try XCTUnwrap(draft.insert(after: id))
        XCTAssertEqual(draft.rows[1].milliseconds, 1750)
        draft.replace(added, with: "新行")
        draft.remove(id)
        draft.shift(by: -100)
        XCTAssertEqual(draft.timeLabel(for: draft.rows[0]), "00:01.650")
        let saved = try LyricsDocument.parse(draft.export().encoded())
        XCTAssertEqual(saved.lines.map(\.text), ["新行", "乙"])
        XCTAssertEqual(saved.lines.map(\.time), [1.65, 2.275])
        for _ in 0..<5 { draft.undo() }
        XCTAssertEqual(draft.rows, original)
        XCTAssertFalse(draft.isDirty)
        XCTAssertFalse(draft.canUndo)
        draft.redo()
        XCTAssertEqual(draft.rows[0].text, "改字")
        draft.shift(by: 100)
        XCTAssertFalse(draft.canRedo)
    }

    func testTimeShiftKeepsGapsAndTranslationsAndDoesNotDoubleApplyOffset() throws {
        let draft = try draft("[offset:100]\n[00:01.200]first\n[00:01.200]译文\n[00:02]\n[01:00.000]last")
        draft.shift(by: 200)
        let saved = try LyricsDocument.parse(draft.export().encoded())
        XCTAssertEqual(saved.lines.map(\.text), ["first\n译文", "", "last"])
        XCTAssertEqual(saved.lines.map(\.time), [1.3, 2.1, 60.1])
        XCTAssertEqual(draft.timeLabel(for: draft.rows.last!), "01:00.100")
    }

    func testEarlyTimesClampAtZeroAndUndoRecoversExactValues() throws {
        let draft = try draft("[00:00]A\n[00:00.050]B\n[00:01]C")
        draft.shift(by: -100)
        let saved = try LyricsDocument.parse(draft.export().encoded())
        XCTAssertEqual(saved.lines.map(\.text), ["A\nB", "C"])
        XCTAssertEqual(saved.lines.map(\.time), [0, 0.9])
        draft.undo()
        XCTAssertEqual(draft.timeLabel(for: draft.rows[1]), "00:00.050")
    }

    func testPlainTextRemainsUntimedAndLastLineCanBeReplaced() throws {
        let draft = try draft("第一段\n\n第二段")
        draft.shift(by: 100)
        XCTAssertFalse(draft.isDirty)
        let original = try LyricsDocument.parse(draft.export().encoded())
        XCTAssertFalse(original.isTimed)
        XCTAssertEqual(original.displayLines(hideBlanks: false).map(\.text), ["第一段", "", "第二段"])
        for row in draft.rows { draft.remove(row.id) }
        XCTAssertThrowsError(try draft.export().encoded())
        let id = try XCTUnwrap(draft.insert(after: nil))
        draft.replace(id, with: "替换")
        XCTAssertEqual(try LyricsDocument.parse(draft.export().encoded()).lines.first?.text, "替换")
    }

    func testRejectsSilentLossOfEditsAndOversizeOutput() throws {
        let draft = try draft("[00:01]first")
        let id = draft.rows[0].id
        for text in [" ", "[01:23]not a second timestamp", String(repeating: "a", count: LyricsDocument.maximumBytes)] {
            draft.replace(id, with: text)
            XCTAssertThrowsError(try draft.export().encoded())
        }
        let plain = try self.draft("A\nB")
        plain.replace(plain.rows[0].id, with: "[ar:not a text line]")
        XCTAssertThrowsError(try plain.export().encoded())
    }
}

extension LyricEditingTests {
    func testNewLyricsPasteSplitsLinesAndUndoesTheWholePaste() throws {
        let draft = LyricDraft(document: nil)
        XCTAssertEqual(draft.rows.count, 1)
        let first = try draft.paste("甲\r\n乙\r\n\r\n丙\n", after: draft.rows.first?.id)
        XCTAssertEqual(draft.rows.map(\.text), ["甲", "乙", "", "丙"])
        XCTAssertEqual(draft.rows.first?.id, first)
        XCTAssertFalse(draft.isTimed)
        XCTAssertEqual(try LyricsDocument.parse(draft.export().encoded()).lines.count, 3)
        draft.undo()
        XCTAssertEqual(draft.rows.map(\.text), [""])
        XCTAssertFalse(draft.isDirty)
        draft.redo()
        XCTAssertEqual(draft.rows.last?.text, "丙")
        XCTAssertThrowsError(try draft.paste("   \n ", after: first))
        XCTAssertThrowsError(try draft.paste(String(repeating: "x\n", count: 20_001), after: nil))
        XCTAssertEqual(draft.rows.count, 4)
    }

    func testPlainTextMarksAdvanceAndBlockMixedOrReversedTimes() throws {
        let draft = try draft("甲\n乙\n丙")
        let ids = draft.rows.map(\.id)
        XCTAssertEqual(draft.mark(ids[0], at: 1.1236), ids[1])
        XCTAssertEqual(draft.timeLabel(for: draft.rows[0]), "00:01.124")
        XCTAssertThrowsError(try draft.export().encoded())
        XCTAssertEqual(draft.mark(ids[1], at: 2.111), ids[2])
        XCTAssertNil(draft.mark(ids[2], at: 1.5))
        XCTAssertThrowsError(try draft.export().encoded())
        try draft.setTime("00:03.45", for: ids[2])
        XCTAssertEqual(try LyricsDocument.parse(draft.export().encoded()).lines.map(\.time), [1.124, 2.111, 3.45])
        draft.undo()
        XCTAssertThrowsError(try draft.export().encoded())
        draft.redo()
        try draft.setTime("", for: ids[2])
        XCTAssertThrowsError(try draft.export().encoded())
    }

    func testDirectTimesUseDisplayedOffsetAndNudgeOnlyOneLine() throws {
        let draft = try draft("[00:01]A\n[00:03]B")
        let id = draft.rows[0].id
        draft.shift(by: 500)
        try draft.setTime("0:00.2", for: id)
        draft.nudge(id, by: -100)
        XCTAssertEqual(draft.rows.map(draft.timeLabel), ["00:00.100", "00:03.500"])
        draft.undo()
        XCTAssertEqual(draft.timeLabel(for: draft.rows[0]), "00:00.200")
        _ = draft.mark(id, at: 1.605)
        XCTAssertEqual(try LyricsDocument.parse(draft.export().encoded()).lines.map(\.time), [1.605, 3.5])
        for invalid in ["00:60", "01:11.5555", "-1:01", "abc", "10000:00", "0:1", "0:03x"] {
            XCTAssertThrowsError(try draft.setTime(invalid, for: id))
        }
        XCTAssertEqual(draft.timeLabel(for: draft.rows[0]), "00:01.605")
    }

    func testPastingInsideAnExistingLinePreservesOtherTimestamps() throws {
        let draft = try draft("[00:01]A\n[00:04]B")
        let original = draft.rows
        let id = try draft.paste("一\n二", after: original[0].id)
        XCTAssertEqual(draft.rows.map(\.text), ["A", "一", "二", "B"])
        XCTAssertEqual(draft.rows.map(\.milliseconds), [1000, nil, nil, 4000])
        XCTAssertEqual(draft.rows[1].id, id)
        draft.undo()
        XCTAssertEqual(draft.rows, original)
    }
}

extension LyricEditingTests {
    func testInlinePasteAndUndoKeepFirstTimestampAndRejectInvalidClock() throws {
        let draft = try draft("[00:04]A\n[00:15]B")
        let original = draft.rows
        let first = try draft.paste("甲\n乙", after: original[0].id, replacing: true)
        XCTAssertEqual(draft.rows.map(\.milliseconds), [4000, nil, 15000])
        XCTAssertEqual(draft.export().timingIssue?.id, draft.rows[1].id)
        XCTAssertNil(draft.mark(first, at: .nan))
        XCTAssertEqual(draft.rows.first?.milliseconds, 4000)
        draft.undo()
        XCTAssertEqual(draft.rows, original)
    }
}
