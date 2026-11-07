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

    func testMoveDownAndUpPreservesCurrentIdentityAndChangesNext() {
        var queue = PlaybackQueue()
        XCTAssertTrue(queue.start(tracks[0], in: tracks))
        XCTAssertTrue(queue.move(fromOffsets: [2], toOffset: 1))
        XCTAssertEqual(queue.tracks, [tracks[0],tracks[2],tracks[1]])
        XCTAssertEqual(queue.current, tracks[0])
        XCTAssertTrue(queue.next())
        XCTAssertEqual(queue.current, tracks[2])
        XCTAssertTrue(queue.move(fromOffsets: [0], toOffset: 3))
        XCTAssertEqual(queue.tracks, [tracks[2],tracks[1],tracks[0]])
        XCTAssertEqual(queue.current, tracks[2])
        XCTAssertEqual(queue.index, 0)
    }

    func testMovingCurrentSongAnchorsItsNewPositionInEveryMode() {
        for mode in PlaybackMode.allCases {
            var queue = PlaybackQueue(mode: mode)
            XCTAssertTrue(queue.start(tracks[1], in: tracks))
            XCTAssertTrue(queue.move(fromOffsets: [1], toOffset: 3))
            XCTAssertEqual(queue.current, tracks[1])
            XCTAssertEqual(queue.index, 2)
            XCTAssertEqual(queue.mode, mode)
            if mode == .repeatOne {
                XCTAssertTrue(queue.advanceAfterCompletion())
                XCTAssertEqual(queue.current, tracks[1])
            } else if mode == .sequential {
                XCTAssertFalse(queue.advanceAfterCompletion())
            } else if mode == .repeatAll {
                XCTAssertTrue(queue.advanceAfterCompletion())
                XCTAssertEqual(queue.current, tracks[0])
            }
        }
    }

    func testNonContiguousBatchMovesKeepRelativeOrderAtEitherEnd() {
        let items = (0..<6).map { LibraryTrack(relativePath: "\($0).flac") }
        var queue = PlaybackQueue()
        XCTAssertTrue(queue.start(items[3], in: items))
        XCTAssertTrue(queue.move(fromOffsets: [1,4], toOffset: 6))
        XCTAssertEqual(queue.tracks, [items[0],items[2],items[3],items[5],items[1],items[4]])
        XCTAssertEqual(queue.current, items[3])
        XCTAssertTrue(queue.move(fromOffsets: [4,5], toOffset: 0))
        XCTAssertEqual(queue.tracks, [items[1],items[4],items[0],items[2],items[3],items[5]])
        XCTAssertEqual(queue.current, items[3])
    }

    func testInvalidAndNoOpMovesPreserveTheEntireQueue() {
        var empty = PlaybackQueue()
        XCTAssertFalse(empty.move(fromOffsets: [0], toOffset: 0))
        var queue = PlaybackQueue(mode: .shuffle)
        XCTAssertTrue(queue.start(tracks[0], in: tracks))
        let before = queue
        for (offsets, destination) in [(IndexSet(), 0), ([3], 0), ([0], -1), ([0], 4), ([0], 0), ([0], 1), ([0,1,2], 3)] {
            XCTAssertFalse(queue.move(fromOffsets: offsets, toOffset: destination))
            XCTAssertEqual(queue, before)
        }
    }

    func testShuffleBagAndHistoryFollowTrackIdentitiesAfterMove() throws {
        let items = (0..<7).map { LibraryTrack(relativePath: "\($0).flac") }
        var queue = PlaybackQueue(mode: .shuffle), random = SeededQueueRandom()
        XCTAssertTrue(queue.start(items[0], in: items))
        for _ in 0..<3 { XCTAssertTrue(queue.next(using: &random)) }
        XCTAssertTrue(queue.previous())
        var original = queue, originalRandom = random
        let current = queue.current
        XCTAssertTrue(queue.move(fromOffsets: [0,2,6], toOffset: 4))
        XCTAssertEqual(queue.current, current)
        // Includes existing forward history and the unvisited bag of this round.
        for _ in 0..<4 {
            XCTAssertTrue(original.next(using: &originalRandom))
            XCTAssertTrue(queue.next(using: &random))
            XCTAssertEqual(queue.current, original.current)
        }
        for _ in 0..<4 {
            XCTAssertTrue(original.previous())
            XCTAssertTrue(queue.previous())
            XCTAssertEqual(queue.current, original.current)
        }
    }

    func testQueueSelectionKeepsManualOrderAndRejectsMissingTrack() {
        var queue = PlaybackQueue()
        XCTAssertTrue(queue.start(tracks[0], in: tracks))
        XCTAssertTrue(queue.move(fromOffsets: [2], toOffset: 0))
        XCTAssertTrue(queue.select(tracks[1]))
        XCTAssertEqual(queue.tracks, [tracks[2],tracks[0],tracks[1]])
        XCTAssertEqual(queue.current, tracks[1])
        let before = queue
        XCTAssertFalse(queue.select(LibraryTrack(relativePath: "missing.flac")))
        XCTAssertEqual(queue, before)
    }

    func testDragPayloadMapsSelectedIdentitiesToInsertionOffsets() throws {
        let drag = QueueDrag(queueID: UUID(), order: ["a", "b", "c", "d"], moving: ["a","c"])
        for destination in 0...4 { XCTAssertEqual(drag.offsets(to: destination), [0,2]) }
    }

    func testInvalidDragPayloadCannotAddressOtherOrDuplicateItems() {
        let context = UUID()
        XCTAssertNil(QueueDrag(queueID: context, order: ["a","b"], moving: []).offsets(to: 0))
        XCTAssertNil(QueueDrag(queueID: context, order: ["a","b"], moving: ["missing"]).offsets(to: 0))
        XCTAssertNil(QueueDrag(queueID: context, order: ["a","a"], moving: ["a"]).offsets(to: 0))
        XCTAssertNil(QueueDrag(queueID: context, order: ["a","b"], moving: ["a"]).offsets(to: -1))
        XCTAssertNil(QueueDrag(queueID: context, order: ["a","b"], moving: ["a"]).offsets(to: 3))
    }

    func testDragPayloadRoundTripsQueueIdentities() throws {
        let drag = QueueDrag(queueID: UUID(), order: ["a","b","c"], moving: ["b","c"])
        let received = try QueueDrag.decode(drag.encoded())
        XCTAssertEqual(received.queueID, drag.queueID)
        XCTAssertEqual(received.order, drag.order)
        XCTAssertEqual(received.moving, drag.moving)
    }
}

private struct SeededQueueRandom: RandomNumberGenerator {
    var state: UInt64 = 42
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}
