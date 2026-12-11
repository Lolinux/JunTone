import AppKit
import XCTest
@testable import JunTone

@MainActor
final class PlaylistTableTests: XCTestCase {
    private func fixture() async throws -> (PlaylistModel, SavedPlaylist, MusicLibrarySnapshot) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let index = SQLiteLibraryIndex(fileURL: root.appending(path: "library.sqlite"))
        _ = try await index.replace(indexFixture(paths: ["a.flac","b.flac","c.flac","d.flac"]))
        let library = try await index.librarySnapshot()
        let empty = try await index.editPlaylist(.create(id: "playlist", name: "list"))[0]
        let filled = try await index.editPlaylist(.insert(id: empty.id, revision: empty.revision,
                                                        items: library.tracks.prefix(3).map { PlaylistItem.capture($0, in: library) }, at: nil))[0]
        let model = PlaylistModel(store: index)
        model.restoreIfNeeded(); try await settle(model)
        return (model, filled, library)
    }
    private func settle(_ model: PlaylistModel) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while model.isWorking && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertFalse(model.isWorking)
    }
    private func setup(_ view: PlaylistTable) -> (PlaylistTable.Coordinator, NSTableView, NSScrollView) {
        let table = PlaylistRefreshTable(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        for id in ["number","title","artist","album"] { table.addTableColumn(NSTableColumn(identifier: .init(id))) }
        let coordinator = view.makeCoordinator()
        coordinator.table = table; table.dataSource = coordinator; table.delegate = coordinator
        let scroll = NSScrollView(); scroll.documentView = table
        coordinator.update(view, scroll: scroll)
        return (coordinator,table,scroll)
    }
    func testInspectMissingPlaylistItemUsesSavedTagsAndHidesSyntheticFilename() async throws {
        let (model, saved, library) = try await fixture()
        var list = saved
        list.items.append(PlaylistItem(track: LibraryTrack(relativePath: "unlinked-id"), title: "原曲",
                                       artist: "歌手", album: nil, sourceName: "导入", isUnlinked: true))
        var info: SongInformation?
        let view = PlaylistTable(playlist: list, library: library, model: model, currentID: list.items[0].id,
                                 playbackState: .paused, play: { _ in XCTFail() }, enqueue: { _ in XCTFail() },
                                 showInfo: { info = $0 })
        let (coordinator, table, scroll) = setup(view)
        table.selectRowIndexes([0, 1], byExtendingSelection: false)
        XCTAssertNil(coordinator.menu(0)?.item(withTitle: "歌曲信息…"))
        let item = try XCTUnwrap(coordinator.menu(3)?.item(withTitle: "歌曲信息…"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        XCTAssertEqual(info?.title, "原曲")
        XCTAssertEqual(info?.artist, "歌手")
        XCTAssertNil(info?.fileName)
        withExtendedLifetime(scroll) {}
    }

    func testNativeMultiRowReorderPersistsAndKeepsSelectedIdentities() async throws {
        let (model,list,library) = try await fixture()
        let view = PlaylistTable(playlist: list, library: library, model: model, currentID: nil, playbackState: .paused, play: { _ in XCTFail("Editing must not play") }, enqueue: { _ in XCTFail("Editing must not enqueue") })
        let (coordinator, table, scroll) = setup(view)
        table.selectRowIndexes([0,2], byExtendingSelection: false)
        let item = try XCTUnwrap(coordinator.tableView(table, pasteboardWriterForRow: 0) as? NSPasteboardItem)
        let info = PlaylistTestDrag(source: table, items: [item])
        defer { info.dispose() }
        XCTAssertEqual(coordinator.tableView(table, validateDrop: info, proposedRow: 3, proposedDropOperation: .on), .move)
        XCTAssertTrue(coordinator.tableView(table, acceptDrop: info, row: 3, dropOperation: .above))
        try await settle(model)
        let saved = try XCTUnwrap(model.playlists.first)
        XCTAssertEqual(saved.items.map(\.id), [list.items[1].id,list.items[0].id,list.items[2].id])
        coordinator.update(PlaylistTable(playlist: saved, library: library, model: model, currentID: nil, playbackState: .paused, play: { _ in }, enqueue: { _ in }), scroll: scroll)
        XCTAssertEqual(table.selectedRowIndexes, [1,2])
        XCTAssertFalse(coordinator.tableView(table, acceptDrop: info, row: 0, dropOperation: .above), "Old revision rejected")
    }
    func testBulkReorderCarriesOneCompletePayloadAndPreservesNoncontiguousSelection() async throws {
        let (model,list,library) = try await fixture()
        let view = PlaylistTable(playlist: list, library: library, model: model, currentID: nil, playbackState: .paused, play: { _ in XCTFail("Dragging must not play") }, enqueue: { _ in })
        let (coordinator,table,scroll) = setup(view)
        table.selectRowIndexes([0,2], byExtendingSelection: false)
        let writers = list.items.indices.compactMap { row -> NSPasteboardItem? in
            guard table.selectedRowIndexes.contains(row) else { return nil }
            return coordinator.tableView(table, pasteboardWriterForRow: row) as? NSPasteboardItem
        }
        XCTAssertEqual(writers.count, 1)
        let payload = try XCTUnwrap(writers.first?.data(forType: PlaylistOrderDrag.type))
        let drag = try JSONDecoder().decode(PlaylistOrderDrag.self, from: payload)
        XCTAssertEqual(drag.moving, [list.items[0].id,list.items[2].id])
        XCTAssertEqual(drag.order, list.items.map(\.id))
        XCTAssertEqual(drag.reordered(list, to: 3), [list.items[1].id,list.items[0].id,list.items[2].id])
        XCTAssertEqual(table.selectedRowIndexes, [0,2])
        table.selectRowIndexes(IndexSet(list.items.indices), byExtendingSelection: false)
        XCTAssertEqual(list.items.indices.compactMap { coordinator.tableView(table, pasteboardWriterForRow: $0) }.count, 1)
        withExtendedLifetime(scroll) {}
    }

    func testPausedToFailedUsesFailureMarkerAndOnlyRefreshesPosition() async throws {
        let (model,list,library) = try await fixture()
        func view(_ state: PlaybackState) -> PlaylistTable {
            PlaylistTable(playlist: list, library: library, model: model, currentID: list.items[0].id, playbackState: state, play: { _ in }, enqueue: { _ in })
        }
        let (coordinator,table,scroll) = setup(view(.paused))
        let counter = try XCTUnwrap(table as? PlaylistRefreshTable)
        let reloads = counter.fullReloads
        table.selectRowIndexes([2], byExtendingSelection: false)
        coordinator.update(view(.failed), scroll: scroll)
        XCTAssertEqual(counter.changedRows.last, [0])
        XCTAssertEqual(counter.changedColumns.last, [0])
        XCTAssertEqual(counter.fullReloads, reloads)
        XCTAssertEqual(table.selectedRowIndexes, [2])
        let cell = try XCTUnwrap(coordinator.tableView(table, viewFor: table.tableColumns[0], row: 0))
        XCTAssertTrue(cell.subviews.compactMap { ($0 as? NSImageView)?.toolTip }.contains("当前歌曲，播放失败"))
    }

    func testCurrentMarkerRefreshesPositionColumnWithoutLosingOtherSelection() async throws {
        let (model,list,library) = try await fixture()
        func view(_ id: String?, playing: Bool) -> PlaylistTable {
            PlaylistTable(playlist: list, library: library, model: model, currentID: id, playbackState: playing ? .playing : .paused, play: { _ in }, enqueue: { _ in })
        }
        let (coordinator,table,scroll) = setup(view(nil, playing: false))
        let counter = try XCTUnwrap(table as? PlaylistRefreshTable)
        let reloads = counter.fullReloads
        table.selectRowIndexes([2], byExtendingSelection: false)
        coordinator.update(view(list.items[0].id, playing: true), scroll: scroll)
        XCTAssertEqual(counter.changedRows.last, [0])
        XCTAssertEqual(counter.changedColumns.last, [0], "Playback marker belongs to the position column")
        coordinator.update(view(list.items[0].id, playing: false), scroll: scroll)
        XCTAssertEqual(counter.changedRows.last, [0])
        coordinator.update(view(list.items[1].id, playing: true), scroll: scroll)
        XCTAssertEqual(counter.changedRows.last, [0,1])
        XCTAssertEqual(counter.changedColumns.last, [0])
        XCTAssertEqual(counter.fullReloads, reloads)
        XCTAssertEqual(table.selectedRowIndexes, [2])
    }

    func testLibraryDropInsertsAtGapAndRejectsExternalOrStalePayload() async throws {
        let (model,list,library) = try await fixture()
        let view = PlaylistTable(playlist: list, library: library, model: model, currentID: nil, playbackState: .paused, play: { _ in }, enqueue: { _ in })
        let (coordinator,table,scroll) = setup(view)
        let item = NSPasteboardItem()
        item.setData(try LibraryQueueDrag(revision: library.revision, ids: [library.tracks[3].id]).encoded(), forType: .init(LibraryQueueDrag.typeIdentifier))
        let info = PlaylistTestDrag(source: table, items: [item,item]), external = PlaylistTestDrag(source: nil, items: [item])
        defer { info.dispose(); external.dispose() }
        XCTAssertFalse(coordinator.tableView(table, acceptDrop: external, row: 1, dropOperation: .above))
        XCTAssertEqual(coordinator.tableView(table, validateDrop: info, proposedRow: 1, proposedDropOperation: .above), .copy)
        XCTAssertTrue(coordinator.tableView(table, acceptDrop: info, row: 1, dropOperation: .above))
        try await settle(model)
        let saved = try XCTUnwrap(model.playlists.first)
        XCTAssertEqual(saved.items.map(\.id), [list.items[0].id,library.tracks[3].id,list.items[1].id,list.items[2].id])
        var changed = library; changed.folders[0].revision = "new"
        coordinator.update(PlaylistTable(playlist: saved, library: changed, model: model, currentID: nil, playbackState: .paused, play: { _ in }, enqueue: { _ in }), scroll: scroll)
        XCTAssertFalse(coordinator.tableView(table, acceptDrop: info, row: 0, dropOperation: .above))
    }
    func testActivationCommitsClickedTargetBeforeStartingPlayback() async throws {
        let (model,list,library) = try await fixture()
        weak var actionTable: NSTableView?
        var started: [String] = [], selectedAtStart = IndexSet()
        let view = PlaylistTable(playlist: list, library: library, model: model, currentID: nil, playbackState: .paused, play: {
            started.append($0); selectedAtStart = actionTable?.selectedRowIndexes ?? []
        }, enqueue: { _ in })
        let (coordinator,table,scroll) = setup(view)
        actionTable = table
        table.selectRowIndexes([0], byExtendingSelection: false)
        let native = try XCTUnwrap(table as? PlaylistRefreshTable)
        native.clicked = -1 // neither a stale selectedRow nor clickedRow may choose the target
        coordinator.playRow(1)
        XCTAssertEqual(started, [list.items[1].id])
        XCTAssertEqual(selectedAtStart, [1], "An activation of B must commit B even if native selection still points at A")
        XCTAssertEqual(table.selectedRowIndexes, [1])
        withExtendedLifetime(scroll) {}
    }

    func testAThenDoubleBStartsOnlyBAndCommitsItsSelectionWithStaleNativeContext() async throws {
        let (model,list,library) = try await fixture()
        var starts: [String] = [], selectionAtStart = IndexSet()
        weak var actionTable: NSTableView?
        let view = PlaylistTable(playlist: list, library: library, model: model, currentID: nil, playbackState: .paused, play: {
            starts.append($0); selectionAtStart = actionTable?.selectedRowIndexes ?? []
        }, enqueue: { _ in XCTFail("No automatic enqueue") })
        let (coordinator,table,scroll) = setup(view)
        let native = try XCTUnwrap(table as? PlaylistRefreshTable)
        actionTable = table; native.activateRow = { coordinator.playRow($0) }
        native.clicked = -1
        native.selectRowIndexes([0], byExtendingSelection: false)
        native.completedClick(row: 0, timestamp: 10)
        XCTAssertTrue(starts.isEmpty)
        native.completedClick(row: 1, timestamp: 10.1)
        XCTAssertTrue(starts.isEmpty, "A then B is two selections, not a double-click")
        XCTAssertEqual(native.selectedRowIndexes, [1])
        native.completedClick(row: 1, timestamp: 10.2)
        XCTAssertEqual(starts, [list.items[1].id])
        XCTAssertEqual(selectionAtStart, [1])
        native.completedClick(row: 1, timestamp: 10.3)
        XCTAssertEqual(starts.count, 1, "A third click must not duplicate playback activation")
        native.cancelClicks()
        native.completedClick(row: 1, timestamp: 10.35)
        XCTAssertEqual(starts.count, 1, "A drag/menu/key/data boundary resets the pair")
        withExtendedLifetime(scroll) {}
    }

    func testSelectionDoesNotPlayReturnUsesSelectedStartAndRemoveOnlyEditsSavedList() async throws {
        let (model,list,library) = try await fixture()
        let playback = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        playback.play(library.tracks[0], in: library.tracks, bookmarks: library.playbackBookmarks)
        try await playbackSettled(playback)
        playback.togglePlayback(); try await playbackSettled(playback)
        playback.seek(to: 31); try await playbackSettled(playback)
        var starts: [String] = []
        let view = PlaylistTable(playlist: list, library: library, model: model, currentID: nil, playbackState: .paused, play: { starts.append($0) }, enqueue: { _ in XCTFail("No enqueue") })
        let (coordinator,table,scroll) = setup(view)
        table.selectRowIndexes([1], byExtendingSelection: false)
        XCTAssertTrue(starts.isEmpty)
        coordinator.playSelected()
        XCTAssertEqual(starts, [list.items[1].id])
        table.selectRowIndexes([1,2], byExtendingSelection: false)
        let menu = try XCTUnwrap(coordinator.menu(1))
        XCTAssertEqual(menu.items.map(\.title), ["播放","加入队列","","从播放列表移除"])
        coordinator.removeSelected(); try await settle(model)
        XCTAssertEqual(model.playlists[0].items.map(\.id), [list.items[0].id])
        XCTAssertEqual(playback.queue.tracks, library.tracks)
        XCTAssertEqual(playback.snapshot.state, .paused)
        XCTAssertEqual(playback.snapshot.position, 31)
        withExtendedLifetime(scroll) {}
        playback.reset(); try await playbackSettled(playback)
    }
    func testLibraryDropMergesMultiSelectionAndRejectsRevisionChanges() async throws {
        let (_,_,library) = try await fixture()
        let one = try LibraryQueueDrag(revision: library.revision, ids: [library.tracks[2].id,library.tracks[0].id]).encoded()
        let two = try LibraryQueueDrag(revision: library.revision, ids: [library.tracks[1].id]).encoded()
        XCTAssertEqual(PlaylistLibraryDrop.tracks([one,one,two], in: library), [library.tracks[2],library.tracks[0],library.tracks[1]])
        var changed = library; changed.folders[0].revision = "new"
        XCTAssertNil(PlaylistLibraryDrop.tracks([one], in: changed))
        XCTAssertNil(PlaylistLibraryDrop.tracks([Data()], in: library))
    }
    func testSidebarDropLoadsProvidersAndCommitsOrderedSelection() async throws {
        let (model,list,library) = try await fixture()
        let data = try LibraryQueueDrag(revision: library.revision, ids: [library.tracks[3].id]).encoded()
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: LibraryQueueDrag.typeIdentifier, visibility: .ownProcess) { completion in
            completion(data, nil)
            return nil
        }
        XCTAssertTrue(PlaylistLibraryDrop.receive([provider,provider], into: list, model: model) { library })
        let deadline = ContinuousClock.now + .seconds(3)
        while model.playlists[0].items.count != 4 && model.errorMessage == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.playlists[0].items.map(\.id), library.tracks.map(\.id))
    }

    func testSidebarDropRevalidatesLibraryAfterAsynchronousRead() async throws {
        let (model,list,original) = try await fixture()
        var current = original
        let data = try LibraryQueueDrag(revision: original.revision, ids: [original.tracks[3].id]).encoded()
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: LibraryQueueDrag.typeIdentifier, visibility: .ownProcess) { completion in
            completion(data, nil)
            return nil
        }
        XCTAssertTrue(PlaylistLibraryDrop.receive([provider], into: list, model: model) { current })
        current.folders[0].revision = "changed-before-read"
        let deadline = ContinuousClock.now + .seconds(3)
        while model.errorMessage == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.playlists, [list])
    }

    private func playbackSettled(_ model: PlaybackModel) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while (model.isLoading || model.isCommandRunning) && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertFalse(model.isLoading || model.isCommandRunning)
    }
}

@MainActor
private final class PlaylistTestDrag: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard = NSPasteboard(name: .init(UUID().uuidString))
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
        draggingSource = source; super.init()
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
private final class PlaylistRefreshTable: PlaylistNativeTable {
    var clicked = -1
    override var clickedRow: Int { clicked }
    var fullReloads = 0
    var changedRows: [IndexSet] = []
    var changedColumns: [IndexSet] = []
    override func reloadData() { fullReloads += 1; super.reloadData() }
    override func reloadData(forRowIndexes rows: IndexSet, columnIndexes columns: IndexSet) {
        changedRows.append(rows); changedColumns.append(columns)
        super.reloadData(forRowIndexes: rows, columnIndexes: columns)
    }
}

extension PlaylistTableTests {
    func testRestyleDoesNotReplacePlaylistSelectionOrStartPlayback() async throws {
        let (model, list, library) = try await fixture()
        let view = PlaylistTable(playlist: list, library: library, model: model, currentID: list.items[0].id,
                                 playbackState: .paused, play: { _ in XCTFail() }, enqueue: { _ in XCTFail() })
        let (coordinator, table, scroll) = setup(view)
        table.selectRowIndexes([0, 2], byExtendingSelection: false)
        let style = InterfaceStyle(size: .large, density: .compact)
        coordinator.update(view, scroll: scroll, style: style)
        XCTAssertEqual(table.rowHeight, style.rowHeight)
        XCTAssertEqual(table.selectedRowIndexes, [0, 2])
        for column in table.tableColumns.dropFirst() {
            let cell = try XCTUnwrap(coordinator.tableView(table, viewFor: column, row: 2) as? NSTableCellView)
            XCTAssertEqual(cell.textField?.font?.pointSize, style.size.points)
        }
    }
}
