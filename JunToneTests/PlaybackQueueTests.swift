import XCTest
@testable import JunTone

final class PlaybackQueueTests: XCTestCase {
    private let tracks = ["中文.flac", "空格 与符号%.flac", "last.flac"].map { LibraryTrack(relativePath: $0) }

    func testEmptyQueueHasNoSelectionOrNavigation() {
        var queue = PlaybackQueue()
        XCTAssertNil(queue.current)
        XCTAssertFalse(queue.hasPrevious)
        XCTAssertFalse(queue.hasNext)
        XCTAssertFalse(queue.previous())
        XCTAssertFalse(queue.next())
    }

    func testStartsAtSelectedTrackAndKeepsOriginalOrder() {
        var queue = PlaybackQueue()
        XCTAssertTrue(queue.start(tracks[1], in: tracks))
        XCTAssertEqual(queue.index, 1)
        XCTAssertEqual(queue.tracks, tracks)
        XCTAssertTrue(queue.previous())
        XCTAssertEqual(queue.current, tracks[0])
        XCTAssertFalse(queue.previous())
        XCTAssertTrue(queue.next())
        XCTAssertTrue(queue.next())
        XCTAssertEqual(queue.current, tracks[2])
        XCTAssertFalse(queue.next())
        XCTAssertEqual(queue.current, tracks[2])
    }

    func testInvalidSelectionDoesNotReplaceExistingQueue() {
        var queue = PlaybackQueue()
        XCTAssertTrue(queue.start(tracks[1], in: tracks))
        XCTAssertFalse(queue.start(LibraryTrack(relativePath: "absent.flac"), in: tracks))
        XCTAssertEqual(queue.current, tracks[1])
        XCTAssertFalse(queue.start(tracks[0], in: []))
        XCTAssertEqual(queue.tracks, tracks)
    }

    func testSingleTrackHasNoWraparound() {
        var queue = PlaybackQueue()
        XCTAssertTrue(queue.start(tracks[0], in: [tracks[0]]))
        XCTAssertFalse(queue.next())
        XCTAssertFalse(queue.previous())
        XCTAssertEqual(queue.current, tracks[0])
    }
}
