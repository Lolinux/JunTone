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
