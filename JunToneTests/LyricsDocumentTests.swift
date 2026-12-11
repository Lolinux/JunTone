import XCTest
@testable import JunTone

final class LyricsDocumentTests: XCTestCase {
    private func parse(_ text: String) throws -> LyricsDocument { try .parse(Data(text.utf8)) }
    func testMultiTimestampFractionsSortingAndTranslation() throws {
        let document = try parse("\u{FEFF}[ti:fixture]\r\n[00:12.345][00:02.3]second\r\n[00:02.300]译文\r\n[00:01]first")
        XCTAssertEqual(document.lines.map(\.time), [1, 2.3, 12.345])
        XCTAssertEqual(document.lines.map(\.text), ["first", "second\n译文", "second"])
        XCTAssertTrue(document.isTimed)
    }
    func testPositiveOffsetAdvancesAndNegativeOffsetDelays() throws {
        XCTAssertEqual(try parse("[offset:1500]\n[00:02]one").lines.first?.time, 0.5)
        XCTAssertEqual(try parse("[offset:-1500]\n[00:02]one").lines.first?.time, 3.5)
        XCTAssertEqual(try parse("[offset:5000]\n[00:02]one").lines.first?.time, 0)
    }
    func testBinarySearchHandlesBeforeFirstExactBoundaryBackwardSeekAndEmptyEnd() throws {
        let document = try parse("[00:01]one\n[00:03]two\n[00:05]")
        XCTAssertNil(document.activeIndex(at: 0))
        XCTAssertEqual(document.activeIndex(at: 1), 0)
        XCTAssertEqual(document.activeIndex(at: 3), 1)
        XCTAssertEqual(document.activeIndex(at: 30), 2)
        XCTAssertEqual(document.activeIndex(at: 1.5), 0)
        XCTAssertNil(document.activeIndex(at: .nan))
        XCTAssertEqual(document.lines.last?.text, "")
    }
    func testPlainTextHasNoSeekTimeline() throws {
        let document = try parse("[ti:fixture]\n纯文本第一行\n\nsecond")
        XCTAssertFalse(document.isTimed)
        XCTAssertEqual(document.lines.map(\.text), ["纯文本第一行", "second"])
        XCTAssertNil(document.activeIndex(at: 20))
    }
    func testUTF16AndGB18030() throws {
        let text = "[00:01]测试文本"
        XCTAssertEqual(try LyricsDocument.parse(XCTUnwrap(text.data(using: .utf16))).lines.first?.text, "测试文本")
        let encoding = String.Encoding(rawValue: 0x80000632)
        XCTAssertEqual(try LyricsDocument.parse(XCTUnwrap(text.data(using: encoding))).lines.first?.text, "测试文本")
    }
    func testInvalidSecondsEmptyAndBounds() throws {
        XCTAssertThrowsError(try parse("[00:60]bad"))
        XCTAssertThrowsError(try parse("[ti:header only]\n"))
        XCTAssertThrowsError(try LyricsDocument.parse(Data(repeating: 65, count: LyricsDocument.maximumBytes + 1)))
        XCTAssertThrowsError(try parse(String(repeating: "[00:01]many\n", count: 20_001)))
        XCTAssertThrowsError(try parse(String(repeating: "plain\n", count: 20_001)))
        XCTAssertThrowsError(try parse(String(repeating: "[00:01]", count: 20_001) + "many tags"))
    }
    func testCancelledParsingStopsBeforePublishing() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try LyricsDocument.parse(Data("[00:01]cancelled".utf8))
        }
        do { _ = try await task.value; XCTFail("Cancelled parse succeeded") } catch is CancellationError {}
    }
}

extension LyricsDocumentTests {
    func testHiddenGapsKeepOriginalSeekTargetsAndEndHighlight() throws {
        let document = try parse("[00:00]A\n[00:01]  \n[00:02]\n[00:04]B\n[00:04]译文\n[00:05]")
        let visible = document.displayLines(hideBlanks: true)
        XCTAssertEqual(visible.map(\.id), [0, 3])
        XCTAssertEqual(visible.map(\.time), [0, 4])
        XCTAssertEqual(visible.last?.text, "B\n译文")
        XCTAssertEqual(document.displayLines(hideBlanks: false), document.lines)
        XCTAssertNil(document.displayID(at: 1.5, hideBlanks: true))
        XCTAssertEqual(document.displayID(at: 1.5, hideBlanks: false), 1)
        XCTAssertEqual(document.displayID(at: 4, hideBlanks: true), 3)
        XCTAssertNil(document.displayID(at: 20, hideBlanks: true))
        XCTAssertEqual(document.displayID(at: 0.5, hideBlanks: true), 0)
    }

    func testPlainTextCanRestoreParagraphGapsWithoutInventingTimes() throws {
        let document = try parse("[ar:test]\r\n\r\nA\r\n\r\n \r\nB\r\n")
        XCTAssertEqual(document.displayLines(hideBlanks: true).map(\.text), ["A", "B"])
        let original = document.displayLines(hideBlanks: false)
        XCTAssertEqual(original.map(\.text), ["A", "", "", "B"])
        XCTAssertTrue(original.allSatisfy { $0.time == nil })
        XCTAssertNil(document.displayID(at: 9, hideBlanks: false))
    }

    func testEmptyTimedLinesOnlyDoNotProducePhantomHighlight() throws {
        let document = try parse("[00:00]\n[00:01]")
        XCTAssertTrue(document.displayLines(hideBlanks: true).isEmpty)
        XCTAssertNil(document.displayID(at: 1, hideBlanks: true))
        XCTAssertEqual(document.displayLines(hideBlanks: false).count, 2)
    }
}

extension LyricsDocumentTests {
    func testSampleFrameBeforeMillisecondBoundaryStillHighlightsTheSoughtLine() throws {
        let document = try LyricsDocument.parse(Data("[00:17.220]A\n[00:18.725]B\n[00:18.726]C".utf8))
        let frame = (18.725 * 44100).rounded(.down) / 44100
        XCTAssertEqual(document.activeIndex(at: frame), 1)
        XCTAssertEqual(document.activeIndex(at: 18.724), 0)
        XCTAssertEqual(document.activeIndex(at: 18.726), 2)
    }
}
