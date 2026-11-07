import AppKit
import XCTest
@testable import JunTone

@MainActor
final class QueueTableTests: XCTestCase {
    private let tracks = ["a.flac", "b.flac", "c.flac", "d.flac"].map { LibraryTrack(relativePath: $0) }

    func testNativeDelegateAcceptsMultiRowDropAndPreservesPausedAudio() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        model.play(tracks[1], in: tracks, bookmark: Data())
        try await settle(model)
        model.togglePlayback(); try await settle(model)
        model.seek(to: 31); try await settle(model)
        let (coordinator, table, scroll) = setup(model)
        XCTAssertTrue(coordinator.responds(to: NSSelectorFromString("tableView:validateDrop:proposedRow:proposedDropOperation:")))
        XCTAssertTrue(coordinator.responds(to: NSSelectorFromString("tableView:acceptDrop:row:dropOperation:")))
        let first = try XCTUnwrap(coordinator.tableView(table, pasteboardWriterForRow: 0) as? NSPasteboardItem)
        let third = try XCTUnwrap(coordinator.tableView(table, pasteboardWriterForRow: 2) as? NSPasteboardItem)
        let info = TestQueueDrag(source: table, items: [first,third])
        defer { info.dispose() }
        XCTAssertEqual(coordinator.tableView(table, validateDrop: info, proposedRow: 4, proposedDropOperation: .above), .move)
        XCTAssertTrue(coordinator.tableView(table, acceptDrop: info, row: 4, dropOperation: .above))
        XCTAssertEqual(model.queue.tracks, [tracks[1],tracks[3],tracks[0],tracks[2]])
        XCTAssertEqual(model.selectedTrack, tracks[1])
        XCTAssertEqual(model.snapshot.state, .paused)
        XCTAssertEqual(model.snapshot.position, 31)
        withExtendedLifetime(scroll) {}
        model.reset(); try await settle(model)
    }

    func testNativeDropRejectsExternalAndObsoletePayloads() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        let (coordinator, table, scroll) = setup(model)
        let item = try XCTUnwrap(coordinator.tableView(table, pasteboardWriterForRow: 2) as? NSPasteboardItem)
        let external = TestQueueDrag(source: nil, items: [item])
        defer { external.dispose() }
        XCTAssertEqual(coordinator.tableView(table, validateDrop: external, proposedRow: 0, proposedDropOperation: .above), [])
        XCTAssertFalse(coordinator.tableView(table, acceptDrop: external, row: 0, dropOperation: .above))
        let old = TestQueueDrag(source: table, items: [item])
        defer { old.dispose() }
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        coordinator.update(model: model, library: MusicLibrarySnapshot(), scroll: scroll)
        XCTAssertFalse(coordinator.tableView(table, acceptDrop: old, row: 0, dropOperation: .above))
        XCTAssertEqual(model.queue.tracks, tracks)
        model.reset(); try await settle(model)
    }

    private func setup(_ model: PlaybackModel) -> (QueueTable.Coordinator, NSTableView, NSScrollView) {
        let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 320, height: 400))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("queue")))
        let coordinator = QueueTable.Coordinator(model: model)
        coordinator.table = table
        table.dataSource = coordinator; table.delegate = coordinator
        let scroll = NSScrollView()
        scroll.documentView = table
        coordinator.update(model: model, library: MusicLibrarySnapshot(), scroll: scroll)
        return (coordinator, table, scroll)
    }
    private func settle(_ model: PlaybackModel) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while (model.isLoading || model.isCommandRunning) && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertFalse(model.isLoading || model.isCommandRunning)
    }
}

@MainActor
private final class TestQueueDrag: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
    let draggingSource: Any?
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    init(source: Any?, items: [NSPasteboardItem]) {
        draggingSource = source
        super.init()
        let copies = items.map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        draggingPasteboard.writeObjects(copies)
    }
    func dispose() { draggingPasteboard.releaseGlobally() }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
