import XCTest
@testable import JunTone

final class PlaybackQueueTests: XCTestCase {
    private let tracks = ["中文.flac", "空格 与符号%.flac", "last.flac"].map { LibraryTrack(relativePath: $0) }

    func testListLoopWrapsManualNavigationAndNaturalCompletion() {
        var queue = PlaybackQueue(mode: .repeatAll)
        XCTAssertTrue(queue.start(tracks[0], in: tracks))
        XCTAssertTrue(queue.previous())
        XCTAssertEqual(queue.current, tracks[2])
        XCTAssertTrue(queue.advanceAfterCompletion())
        XCTAssertEqual(queue.current, tracks[0])
        XCTAssertTrue(queue.next())
        XCTAssertEqual(queue.current, tracks[1])
    }

    func testSingleRepeatAffectsNaturalEndButNotManualNavigation() {
        var queue = PlaybackQueue(mode: .repeatOne)
        XCTAssertTrue(queue.start(tracks[1], in: tracks))
        XCTAssertTrue(queue.advanceAfterCompletion())
        XCTAssertEqual(queue.current, tracks[1])
        XCTAssertTrue(queue.next())
        XCTAssertEqual(queue.current, tracks[2])
        XCTAssertFalse(queue.next())
        XCTAssertTrue(queue.previous())
        XCTAssertEqual(queue.current, tracks[1])
    }

    func testShuffleRoundsAreUniqueAndNeverImmediatelyRepeat() throws {
        var queue = PlaybackQueue(mode: .shuffle)
        var random = SeededQueueRandom()
        XCTAssertTrue(queue.start(tracks[1], in: tracks))
        var firstRound = [try XCTUnwrap(queue.index)]
        for _ in 0..<2 {
            XCTAssertTrue(queue.next(using: &random))
            firstRound.append(try XCTUnwrap(queue.index))
        }
        XCTAssertEqual(Set(firstRound), Set(0..<3))
        var last = try XCTUnwrap(queue.index)
        for _ in 0..<20 {
            var round: [Int] = []
            for _ in tracks {
                XCTAssertTrue(queue.next(using: &random))
                let selected = try XCTUnwrap(queue.index)
                XCTAssertNotEqual(selected, last)
                round.append(selected)
                last = selected
            }
            XCTAssertEqual(Set(round), Set(0..<3))
        }
        XCTAssertEqual(queue.tracks, tracks)
    }

    func testShufflePreviousAndNextReplayActualHistory() {
        var queue = PlaybackQueue(mode: .shuffle)
        var random = SeededQueueRandom()
        XCTAssertTrue(queue.start(tracks[0], in: tracks))
        XCTAssertFalse(queue.hasPrevious)
        XCTAssertTrue(queue.next(using: &random))
        let first = queue.current
        XCTAssertTrue(queue.next(using: &random))
        let second = queue.current
        XCTAssertTrue(queue.previous())
        XCTAssertEqual(queue.current, first)
        XCTAssertTrue(queue.next(using: &random))
        XCTAssertEqual(queue.current, second)
        XCTAssertTrue(queue.previous())
        XCTAssertTrue(queue.previous())
        XCTAssertEqual(queue.current, tracks[0])
        XCTAssertFalse(queue.previous())
        XCTAssertTrue(queue.next(using: &random))
        XCTAssertEqual(queue.current, first)
    }

    func testSwitchingModeKeepsCurrentAndSameModeDoesNotResetHistory() {
        var queue = PlaybackQueue(mode: .shuffle)
        var random = SeededQueueRandom()
        XCTAssertTrue(queue.start(tracks[0], in: tracks))
        XCTAssertTrue(queue.next(using: &random))
        queue.setMode(.shuffle)
        XCTAssertTrue(queue.hasPrevious)
        let current = queue.current
        for mode in PlaybackMode.allCases {
            queue.setMode(mode)
            XCTAssertEqual(queue.current, current)
            XCTAssertEqual(queue.tracks, tracks)
        }
        queue.setMode(.shuffle)
        XCTAssertFalse(queue.hasPrevious)
        XCTAssertTrue(queue.next(using: &random))
        XCTAssertNotEqual(queue.current, current)
    }

    func testAllModesHandleEmptyAndSingleTrackQueues() {
        for mode in PlaybackMode.allCases {
            var queue = PlaybackQueue(mode: mode)
            XCTAssertFalse(queue.hasNext)
            XCTAssertFalse(queue.hasPrevious)
            XCTAssertFalse(queue.advanceAfterCompletion())
            XCTAssertTrue(queue.start(tracks[0], in: [tracks[0]]))
            XCTAssertEqual(queue.advanceAfterCompletion(), mode != .sequential)
            XCTAssertEqual(queue.current, tracks[0])
            XCTAssertEqual(queue.hasNext, mode == .shuffle || mode == .repeatAll)
            XCTAssertEqual(queue.hasPrevious, mode == .repeatAll)
        }
    }

    func testShuffleHistoryHasBoundedBackNavigation() {
        var queue = PlaybackQueue(mode: .shuffle)
        var random = SeededQueueRandom()
        XCTAssertTrue(queue.start(tracks[0], in: tracks))
        for _ in 0..<2200 { XCTAssertTrue(queue.next(using: &random)) }
        var backwards = 0
        while queue.previous() { backwards += 1 }
        XCTAssertEqual(backwards, 1023)
    }

    func testNewSelectionResetsShuffleHistoryAndInvalidSelectionPreservesIt() {
        var queue = PlaybackQueue(mode: .shuffle)
        var random = SeededQueueRandom()
        XCTAssertTrue(queue.start(tracks[0], in: tracks))
        XCTAssertTrue(queue.next(using: &random))
        let before = queue
        XCTAssertFalse(queue.start(LibraryTrack(relativePath: "missing.flac"), in: tracks))
        XCTAssertEqual(queue, before)
        XCTAssertTrue(queue.start(tracks[2], in: tracks))
        XCTAssertEqual(queue.mode, .shuffle)
        XCTAssertFalse(queue.hasPrevious)
    }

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

private struct SeededQueueRandom: RandomNumberGenerator {
    var state: UInt64 = 42
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}
