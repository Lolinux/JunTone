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
