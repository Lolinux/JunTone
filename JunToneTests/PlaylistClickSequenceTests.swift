import Foundation
import XCTest
@testable import JunTone

final class PlaylistClickSequenceTests: XCTestCase {
    func testAThenBThenBIsOneActivationOfB() {
        var clicks = PlaylistClickSequence()
        XCTAssertFalse(clicks.released(row: 3, timestamp: 10, interval: 0.5))
        XCTAssertFalse(clicks.released(row: 4, timestamp: 10.1, interval: 0.5))
        XCTAssertTrue(clicks.released(row: 4, timestamp: 10.2, interval: 0.5))
    }
    func testRapidDifferentRowsAreNotPlaybackCommands() {
        var clicks = PlaylistClickSequence()
        for row in 0..<10 { XCTAssertFalse(clicks.released(row: row, timestamp: 10 + Double(row) * 0.05, interval: 0.5)) }
    }
    func testPairsActivateOnceEachAndThirdClickDoesNotRepeat() {
        var clicks = PlaylistClickSequence()
        XCTAssertFalse(clicks.released(row: 2, timestamp: 10, interval: 0.5))
        XCTAssertTrue(clicks.released(row: 2, timestamp: 10.1, interval: 0.5))
        XCTAssertFalse(clicks.released(row: 2, timestamp: 10.2, interval: 0.5))
        XCTAssertTrue(clicks.released(row: 2, timestamp: 10.3, interval: 0.5))
    }
    func testExpiredAndBackwardsClicksDoNotActivate() {
        var clicks = PlaylistClickSequence()
        XCTAssertFalse(clicks.released(row: 2, timestamp: 10, interval: 0.5))
        XCTAssertFalse(clicks.released(row: 2, timestamp: 11, interval: 0.5))
        XCTAssertFalse(clicks.released(row: 2, timestamp: 9, interval: 0.5))
    }
    func testInvalidRowsAndCancelledGesturesResetThePair() {
        var clicks = PlaylistClickSequence()
        XCTAssertFalse(clicks.released(row: 2, timestamp: 10, interval: 0.5))
        clicks.cancel()
        XCTAssertFalse(clicks.released(row: 2, timestamp: 10.1, interval: 0.5))
        XCTAssertFalse(clicks.released(row: -1, timestamp: 10.2, interval: 0.5))
        XCTAssertFalse(clicks.released(row: 2, timestamp: 10.3, interval: 0.5))
    }
    func testMovingAcrossTheSameRowIsNotADoubleClick() {
        var clicks = PlaylistClickSequence()
        XCTAssertFalse(clicks.released(row: 2, timestamp: 10, interval: 0.5, position: CGPoint(x: 10,y: 10)))
        XCTAssertFalse(clicks.released(row: 2, timestamp: 10.1, interval: 0.5, position: CGPoint(x: 200,y: 10)))
        XCTAssertTrue(clicks.released(row: 2, timestamp: 10.2, interval: 0.5, position: CGPoint(x: 201,y: 11)))
    }
}
