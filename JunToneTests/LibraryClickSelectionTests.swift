import Foundation
import XCTest
@testable import JunTone

final class LibraryClickSelectionTests: XCTestCase {
    private let batch = IndexSet(0..<10_000)

    func testPlainClickCollapsesAtReleaseWithoutADeferredTimer() {
        var click = LibraryClickSelection()
        XCTAssertNil(click.begin(row: 250, selection: batch, clickCount: 1, timestamp: 10, doubleClickInterval: 0.5, unmodified: true))
        XCTAssertEqual(click.end(releasedRow: 250), [250])
        XCTAssertNil(click.end(releasedRow: 250), "A release is consumed once")
    }
    func testDragCancelsCollapseAndCannotRestoreAnOldBatchOnLaterClicks() {
        var click = LibraryClickSelection()
        _ = click.begin(row: 250, selection: batch, clickCount: 1, timestamp: 10, doubleClickInterval: 0.5, unmodified: true)
        click.cancel() // native drag session began; selection must remain intact
        XCTAssertNil(click.end(releasedRow: 250))
        XCTAssertNil(click.begin(row: 250, selection: [250], clickCount: 2, timestamp: 10.2, doubleClickInterval: 0.5, unmodified: true))
    }
    func testDoubleClickRestoresTheOriginalNoncontiguousBatchBeforeActivation() {
        var click = LibraryClickSelection()
        let original: IndexSet = [0,4,20]
        _ = click.begin(row: 4, selection: original, clickCount: 1, timestamp: 10, doubleClickInterval: 0.5, unmodified: true)
        XCTAssertEqual(click.end(releasedRow: 4), [4])
        XCTAssertEqual(click.begin(row: 4, selection: [4], clickCount: 2, timestamp: 10.2, doubleClickInterval: 0.5, unmodified: true), original)
        XCTAssertNil(click.end(releasedRow: 4), "Second release must not collapse the restored batch")
    }
    func testModifiedSingleAndDoubleClicksRemainOwnedByAppKit() {
        for count in [1,2] {
            var click = LibraryClickSelection()
            XCTAssertNil(click.begin(row: 4, selection: batch, clickCount: count, timestamp: 10, doubleClickInterval: 0.5, unmodified: false))
            XCTAssertNil(click.end(releasedRow: 4))
        }
    }
    func testReleaseOutsideRowOrWithoutMouseUpDoesNotCollapseSelection() {
        for release: Int? in [nil,-1,5] {
            var click = LibraryClickSelection()
            _ = click.begin(row: 4, selection: batch, clickCount: 1, timestamp: 10, doubleClickInterval: 0.5, unmodified: true)
            XCTAssertNil(click.end(releasedRow: release))
            XCTAssertNil(click.begin(row: 4, selection: [4], clickCount: 2, timestamp: 10.2, doubleClickInterval: 0.5, unmodified: true))
        }
    }
    func testDifferentRowsExpiredClicksAndCancellationCannotResurrectSelection() {
        for (row,time) in [(5,10.2),(4,10.7),(4,9.9)] {
            var click = LibraryClickSelection()
            _ = click.begin(row: 4, selection: batch, clickCount: 1, timestamp: 10, doubleClickInterval: 0.5, unmodified: true)
            _ = click.end(releasedRow: 4)
            XCTAssertNil(click.begin(row: row, selection: [row], clickCount: 2, timestamp: time, doubleClickInterval: 0.5, unmodified: true))
        }
        var click = LibraryClickSelection()
        _ = click.begin(row: 4, selection: batch, clickCount: 1, timestamp: 10, doubleClickInterval: 0.5, unmodified: true)
        _ = click.end(releasedRow: 4)
        click.cancel() // keyboard, menu, data reorder or external selection
        XCTAssertNil(click.begin(row: 4, selection: [4], clickCount: 2, timestamp: 10.2, doubleClickInterval: 0.5, unmodified: true))
    }
    func testSingleSelectionEmptySpaceAndUnselectedRowKeepNativeBehavior() {
        for (selection,row) in [(IndexSet(),4),(IndexSet(integer: 4),4),(IndexSet([0,2]),4),(batch,-1)] {
            var click = LibraryClickSelection()
            XCTAssertNil(click.begin(row: row, selection: selection, clickCount: 1, timestamp: 10, doubleClickInterval: 0.5, unmodified: true))
            XCTAssertNil(click.end(releasedRow: row))
        }
    }
}
