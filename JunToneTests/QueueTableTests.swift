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

    func testLibraryDropAddsMultipleRowsToEmptyQueueWithoutPlaying() throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        let library = queueLibrary()
        let (coordinator, table, scroll) = setup(model, library: library)
        let item = try libraryItem(library, ids: [library.tracks[2].id,library.tracks[0].id])
        let info = TestQueueDrag(source: table, items: [item,item])
        defer { info.dispose() }
        XCTAssertEqual(coordinator.tableView(table, validateDrop: info, proposedRow: 0, proposedDropOperation: .on), .copy)
        XCTAssertTrue(coordinator.tableView(table, acceptDrop: info, row: 0, dropOperation: .above))
        XCTAssertEqual(model.queue.tracks, [library.tracks[2],library.tracks[0]])
        XCTAssertNil(model.selectedTrack)
        XCTAssertEqual(model.snapshot.state, .idle)
        coordinator.update(model: model, library: library, scroll: scroll)
        XCTAssertEqual(coordinator.tableView(table, validateDrop: info, proposedRow: 2, proposedDropOperation: .above), [])
        XCTAssertFalse(coordinator.tableView(table, acceptDrop: info, row: 2, dropOperation: .above))
    }

    func testLibraryDropInsertsAtGapAndRejectsStaleUnavailableAndExternalData() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        var library = queueLibrary()
        let items = library.tracks
        model.play(items[1], in: [items[0],items[1]], bookmarks: library.playbackBookmarks)
        try await settle(model)
        model.togglePlayback(); try await settle(model)
        model.seek(to: 31); try await settle(model)
        let (coordinator, table, scroll) = setup(model, library: library)
        let item = try libraryItem(library, ids: [items[2].id])
        let info = TestQueueDrag(source: table, items: [item])
        let external = TestQueueDrag(source: nil, items: [item])
        defer { info.dispose(); external.dispose() }
        XCTAssertFalse(coordinator.tableView(table, acceptDrop: external, row: 1, dropOperation: .above))
        XCTAssertFalse(coordinator.tableView(table, acceptDrop: info, row: -1, dropOperation: .above))
        library.folders[0].state = .offline
        coordinator.update(model: model, library: library, scroll: scroll)
        XCTAssertFalse(coordinator.tableView(table, acceptDrop: info, row: 1, dropOperation: .above))
        library.folders[0].state = .available
        coordinator.update(model: model, library: library, scroll: scroll)
        XCTAssertTrue(coordinator.tableView(table, acceptDrop: info, row: 1, dropOperation: .above))
        XCTAssertEqual(model.queue.tracks, [items[0],items[2],items[1]])
        XCTAssertEqual(model.selectedTrack, items[1])
        XCTAssertEqual(model.snapshot.state, .paused)
        XCTAssertEqual(model.snapshot.position, 31)
        let stale = try libraryItem(library, ids: [items[3].id])
        let staleInfo = TestQueueDrag(source: table, items: [stale])
        defer { staleInfo.dispose() }
        library.folders[0].revision = "new"
        coordinator.update(model: model, library: library, scroll: scroll)
        XCTAssertFalse(coordinator.tableView(table, acceptDrop: staleInfo, row: 0, dropOperation: .above))
        model.reset(); try await settle(model)
    }

    func testQueueInfoUsesClickedRowAndPreservesPlaybackAndQueue() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        let library = MusicLibrarySnapshot(tracks: tracks, metadata: [tracks[2].id: TrackMetadata(title: "第三首")])
        let (coordinator, table, scroll) = setup(model, library: library)
        var info: SongInformation?
        coordinator.showInfo = { info = $0 }
        table.selectRowIndexes([0, 1], byExtendingSelection: false)
        XCTAssertNil(coordinator.menu(row: 1)?.item(withTitle: "歌曲信息…"))
        let item = try XCTUnwrap(coordinator.menu(row: 2)?.item(withTitle: "歌曲信息…"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        XCTAssertEqual(info?.title, "第三首")
        XCTAssertEqual(model.selectedTrack, tracks[0])
        XCTAssertEqual(model.queue.tracks, tracks)
        XCTAssertEqual(model.snapshot.state, .playing)
        withExtendedLifetime(scroll) {}
        model.reset(); try await settle(model)
    }

    func testQueueMenuOnlyRemovesAndSelectionRemovesMultipleWithoutLibraryMutation() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        let (coordinator, table, scroll) = setup(model)
        table.selectRowIndexes([1,3], byExtendingSelection: false)
        let menu = try XCTUnwrap(coordinator.menu(row: 3))
        XCTAssertEqual(menu.items.map(\.title), ["从队列移除"])
        coordinator.removeSelected()
        XCTAssertEqual(model.queue.tracks, [tracks[0],tracks[2]])
        XCTAssertEqual(model.selectedTrack, tracks[0])
        XCTAssertEqual(model.snapshot.state, .playing)
        withExtendedLifetime(scroll) {}
        model.reset(); try await settle(model)
    }

    func testQueueEditsUseRowUpdatesAndKeepSelectionWithoutFullReload() throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        let items = (0..<10_000).map { LibraryTrack(relativePath: "\($0).flac", sourceID: "a") }
        let library = MusicLibrarySnapshot(folders: [MusicFolder(id: "a", name: "a", bookmark: Data(), revision: "r", location: "", state: .available, trackCount: items.count)], tracks: items)
        _ = model.enqueue(Array(items.prefix(9_998)), bookmarks: library.playbackBookmarks)
        let (coordinator, table, scroll) = setup(model, library: library)
        let counter = try XCTUnwrap(table as? QueueUpdateTable)
        let initialReloads = counter.fullReloads
        table.selectRowIndexes([5,9], byExtendingSelection: false)
        _ = model.enqueue(Array(items.suffix(2)), at: 3, bookmarks: library.playbackBookmarks)
        coordinator.update(model: model, library: library, scroll: scroll)
        XCTAssertEqual(counter.insertions.last, [3,4])
        XCTAssertEqual(counter.fullReloads, initialReloads)
        XCTAssertEqual(table.numberOfRows, 10_000)
        XCTAssertEqual(table.selectedRowIndexes, [7,11])
        XCTAssertTrue(model.removeFromQueue([items[0].id,items[3].id], expectedIDs: model.queue.tracks.map(\.id), queueID: model.queueID))
        coordinator.update(model: model, library: library, scroll: scroll)
        XCTAssertEqual(counter.removals.last, [0,5])
        XCTAssertEqual(counter.fullReloads, initialReloads)
        XCTAssertEqual(table.numberOfRows, 9_998)
        XCTAssertEqual(table.selectedRowIndexes, [5,9])
        coordinator.update(model: model, library: library, scroll: scroll)
        XCTAssertEqual(counter.fullReloads, initialReloads)
    }

    func testPausedToStoppedRefreshesCurrentMarkerWithoutFullReload() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        model.togglePlayback(); try await settle(model)
        let (coordinator, table, scroll) = setup(model)
        let counter = try XCTUnwrap(table as? QueueUpdateTable)
        let full = counter.fullReloads, partial = counter.partialReloads.count
        table.selectRowIndexes([2], byExtendingSelection: false)
        model.stop(); try await settle(model)
        XCTAssertEqual(model.snapshot.state, .stopped)
        coordinator.update(model: model, library: MusicLibrarySnapshot(), scroll: scroll)
        XCTAssertEqual(counter.partialReloads.count, partial + 1)
        XCTAssertEqual(counter.partialReloads.last, [0])
        XCTAssertEqual(counter.fullReloads, full)
        XCTAssertEqual(table.selectedRowIndexes, [2])
        XCTAssertEqual(model.queue.tracks, tracks)
        model.reset(); try await settle(model)
    }

    func testPlaybackIndicatorUpdatesOnlyAffectedRows() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        let (coordinator, table, scroll) = setup(model)
        let counter = try XCTUnwrap(table as? QueueUpdateTable)
        let initialReloads = counter.fullReloads
        model.togglePlayback(); try await settle(model)
        coordinator.update(model: model, library: MusicLibrarySnapshot(), scroll: scroll)
        XCTAssertEqual(counter.partialReloads.last, [0])
        XCTAssertEqual(counter.fullReloads, initialReloads)
        model.playQueuedTrack(tracks[2].id); try await settle(model)
        coordinator.update(model: model, library: MusicLibrarySnapshot(), scroll: scroll)
        XCTAssertEqual(counter.partialReloads.last, [0,2])
        XCTAssertEqual(counter.fullReloads, initialReloads)
        model.reset(); try await settle(model)
    }

    private func queueLibrary() -> MusicLibrarySnapshot {
        let items = tracks.map { LibraryTrack(relativePath: $0.relativePath, sourceID: "a") }
        let folder = MusicFolder(id: "a", name: "a", bookmark: Data([1]), revision: "r", location: "", state: .available, trackCount: items.count)
        return MusicLibrarySnapshot(folders: [folder], tracks: items)
    }

    private func libraryItem(_ library: MusicLibrarySnapshot, ids: [String]) throws -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setData(try LibraryQueueDrag(revision: library.revision, ids: ids).encoded(), forType: QueueTable.Coordinator.libraryDragType)
        return item
    }

    private func setup(_ model: PlaybackModel, library: MusicLibrarySnapshot = MusicLibrarySnapshot()) -> (QueueTable.Coordinator, NSTableView, NSScrollView) {
        let table = QueueUpdateTable(frame: NSRect(x: 0, y: 0, width: 320, height: 400))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("queue")))
        let coordinator = QueueTable.Coordinator(model: model)
        coordinator.table = table
        table.dataSource = coordinator; table.delegate = coordinator
        let scroll = NSScrollView()
        scroll.documentView = table
        coordinator.update(model: model, library: library, scroll: scroll)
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

@MainActor
private final class QueueUpdateTable: NSTableView {
    var fullReloads = 0
    var partialReloads: [IndexSet] = []
    var insertions: [IndexSet] = []
    var removals: [IndexSet] = []
    override func reloadData() { fullReloads += 1; super.reloadData() }
    override func reloadData(forRowIndexes rows: IndexSet, columnIndexes columns: IndexSet) {
        partialReloads.append(rows); super.reloadData(forRowIndexes: rows, columnIndexes: columns)
    }
    override func insertRows(at indexes: IndexSet, withAnimation animation: NSTableView.AnimationOptions = []) {
        insertions.append(indexes); super.insertRows(at: indexes, withAnimation: animation)
    }
    override func removeRows(at indexes: IndexSet, withAnimation animation: NSTableView.AnimationOptions = []) {
        removals.append(indexes); super.removeRows(at: indexes, withAnimation: animation)
    }
}

extension QueueTableTests {
    func testStyleChangeKeepsQueueIdentityAndSelection() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        model.play(tracks[1], in: tracks, bookmark: Data())
        try await settle(model)
        let id = model.queueID
        let (coordinator, table, scroll) = setup(model)
        table.selectRowIndexes([0, 3], byExtendingSelection: false)
        let style = InterfaceStyle(size: .large, density: .spacious)
        coordinator.update(model: model, library: MusicLibrarySnapshot(), scroll: scroll, style: style)
        XCTAssertEqual(table.rowHeight, style.queueHeight)
        XCTAssertEqual(table.selectedRowIndexes, [0, 3])
        XCTAssertEqual(model.selectedTrack, tracks[1])
        XCTAssertEqual(model.queueID, id)
        XCTAssertEqual(model.queue.tracks, tracks)
        model.reset(); try await settle(model)
    }
}
