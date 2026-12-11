import AppKit
import SwiftUI
import XCTest
import UniformTypeIdentifiers
@testable import JunTone

@MainActor
final class MusicLibraryTableTests: XCTestCase {
    private func rows(_ count: Int = 4) -> [LibraryTableRow] {
        (0..<count).map {
            LibraryTableRow(track: LibraryTrack(relativePath: "\($0).flac", sourceID: "source"), metadata: TrackMetadata(title: "歌曲\($0)", artist: "艺术家", album: "专辑"), source: "来源", state: $0 == 3 ? .offline : .available)
        }
    }
    private func view(_ state: LibrarySelectionFixture, rows: [LibraryTableRow]? = nil, current: String? = nil, playing: Bool = false, excluded: Bool = false, source: Bool = false, preparing: Bool = false, playbackState: PlaybackState? = nil) -> MusicLibraryTable {
        MusicLibraryTable(rows: rows ?? self.rows(), currentTrackID: current, playbackState: playbackState ?? (playing ? .playing : .paused), isExcluded: excluded, isWorking: false, showSource: source, libraryRevision: "revision", selection: Binding(get: { state.selection }, set: { state.published = $0; if !state.deferWrite { state.selection = $0 } }), sortOrder: Binding(get: { state.order }, set: { state.order = $0 }), play: { state.starts.append(($0,$1)); state.selectionWhenPlaying = state.published }, enqueue: { state.enqueued = $0 }, exclude: { state.excluded = $0 }, restore: { state.restored = $0 }, playlists: [], playlistWorking: false, addToPlaylist: { _,_ in }, isPreparing: preparing)
    }
    private func setup(_ view: MusicLibraryTable) -> (MusicLibraryNativeTable.Coordinator, LibraryCountingTable, NSScrollView) {
        let coordinator = MusicLibraryNativeTable.Coordinator(view)
        let table = LibraryCountingTable(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        let scroll = coordinator.makeScrollView(table: table)
        coordinator.update(view, scroll: scroll)
        return (coordinator, table, scroll)
    }
    func testLibraryDragTypeIsExportedInApplicationAndConformsToJSON() throws {
        let declarations = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UTExportedTypeDeclarations") as? [[String: Any]])
        let declaration = try XCTUnwrap(declarations.first { $0["UTTypeIdentifier"] as? String == LibraryQueueDrag.typeIdentifier })
        XCTAssertEqual(declaration["UTTypeConformsTo"] as? [String], [UTType.json.identifier])
        XCTAssertTrue(LibraryQueueDrag.contentType.conforms(to: .json))
        XCTAssertTrue(LibraryQueueDrag.contentType.conforms(to: .data))
        XCTAssertFalse(LibraryQueueDrag.contentType.isDynamic)
        XCTAssertEqual(LibraryQueueDrag.typeIdentifier, "com.juntone.library-queue-tracks", "Existing local drags retain their identifier")
    }

    func testTransientEmptyPreparationCannotPublishDelayedDeselection() {
        let state = LibrarySelectionFixture(), data = rows()
        state.selection = [data[1].id]
        let (coordinator, table, scroll) = setup(view(state, rows: data))
        coordinator.update(view(state, rows: [], preparing: true), scroll: scroll)
        coordinator.tableViewSelectionDidChange(Notification(name: NSTableView.selectionDidChangeNotification, object: table))
        XCTAssertEqual(state.selection, [data[1].id], "Transient reload is not a user deselection")
        coordinator.update(view(state, rows: data), scroll: scroll)
        XCTAssertEqual(table.selectedRowIndexes, [1])
        XCTAssertEqual(state.selection, [data[1].id])
    }
    func testSelectionAndPlaybackTicksDoNotReloadOrActivateLibrary() {
        let state = LibrarySelectionFixture(), data = rows(10_000)
        let (coordinator, table, scroll) = setup(view(state, rows: data))
        let reloads = table.reloads
        table.selectRowIndexes([2], byExtendingSelection: false)
        XCTAssertEqual(state.selection, [data[2].id])
        for i in 0..<100 { coordinator.update(view(state, rows: data, current: data[i % 2].id, playing: i % 3 == 0), scroll: scroll) }
        XCTAssertEqual(table.reloads, reloads)
        XCTAssertEqual(table.selectedRowIndexes, [2])
        XCTAssertTrue(state.starts.isEmpty)
        XCTAssertTrue(state.enqueued.isEmpty)
    }
    func testDoubleClickCommitsClickedSelectionBeforePlaybackAndIgnoresOldEcho() {
        let state = LibrarySelectionFixture(), data = rows()
        state.selection = [data[0].id]; state.deferWrite = true
        let (coordinator, table, scroll) = setup(view(state))
        table.clicked = 1
        coordinator.playClicked()
        XCTAssertEqual(state.starts.map(\.0), [data[1].id])
        XCTAssertEqual(state.starts.first?.1, [data[1].id])
        XCTAssertEqual(state.selectionWhenPlaying, [data[1].id])
        coordinator.update(view(state, current: data[1].id, playing: true), scroll: scroll)
        XCTAssertEqual(table.selectedRowIndexes, [1], "Playback refresh must not restore the pre-click selection")
        state.selection = state.published
        coordinator.update(view(state), scroll: scroll)
        state.selection = [data[2].id]
        coordinator.update(view(state), scroll: scroll)
        XCTAssertEqual(table.selectedRowIndexes, [2], "New external selections still apply")
    }
    func testDoubleClickUsesClickedMemberOfMultiSelectionAndOfflineCannotStart() {
        let state = LibrarySelectionFixture(), data = rows()
        let (coordinator, table, scroll) = setup(view(state))
        table.selectRowIndexes([0,2], byExtendingSelection: false)
        table.clicked = 2; coordinator.playClicked()
        XCTAssertEqual(state.starts.map(\.0), [data[2].id])
        XCTAssertEqual(state.starts.first?.1, [data[0].id,data[2].id])
        table.clicked = 3; coordinator.playClicked()
        XCTAssertEqual(state.starts.count, 1)
        coordinator.playSelected(); XCTAssertEqual(state.starts.count, 1)
        coordinator.update(view(state, excluded: true), scroll: scroll)
        table.clicked = 0; coordinator.playClicked()
        XCTAssertEqual(state.starts.count, 1)
    }
    func testReorderAndDataRefreshKeepIdentityAndDoNotReplay() {
        let state = LibrarySelectionFixture(), data = rows()
        let (coordinator, table, scroll) = setup(view(state))
        table.selectRowIndexes([0,2], byExtendingSelection: false)
        coordinator.update(view(state), scroll: scroll) // acknowledge native write
        coordinator.update(view(state, rows: data.reversed()), scroll: scroll)
        XCTAssertEqual(table.selectedRowIndexes, [1,3])
        state.selection = []
        coordinator.update(view(state, rows: data.reversed(), source: true), scroll: scroll)
        XCTAssertTrue(table.selectedRowIndexes.isEmpty)
        XCTAssertEqual(table.tableColumns.map(\.identifier.rawValue), ["title","artist","album","source"])
        coordinator.update(view(state, rows: data.reversed()), scroll: scroll)
        XCTAssertEqual(table.tableColumns.count, 3)
        XCTAssertTrue(state.starts.isEmpty)
    }
    func testHeaderSortMapsToExistingGlobalComparatorsWithoutReloadingData() {
        let state = LibrarySelectionFixture()
        let (coordinator, table, scroll) = setup(view(state))
        let reloads = table.reloads
        table.sortDescriptors = [NSSortDescriptor(key: "artist", ascending: false, selector: #selector(NSString.localizedStandardCompare(_:)))]
        XCTAssertEqual(state.order, [KeyPathComparator(\LibraryTableRow.artist, comparator: .localizedStandard, order: .reverse)])
        coordinator.update(view(state), scroll: scroll)
        XCTAssertEqual(table.sortDescriptors.first?.key, "artist")
        XCTAssertEqual(table.sortDescriptors.first?.ascending, false)
        XCTAssertEqual(table.reloads, reloads)
    }
    func testContextMenuCapturesNativeSelectionAndRecoveryIsSeparate() throws {
        let state = LibrarySelectionFixture(), data = rows()
        let (coordinator, table, scroll) = setup(view(state))
        table.selectRowIndexes([0,1], byExtendingSelection: false)
        let menu = try XCTUnwrap(coordinator.menu(1))
        let enqueue = try XCTUnwrap(menu.items.first(where: { $0.title == "加入队列" }))
        table.selectRowIndexes([2], byExtendingSelection: false)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(enqueue.action), to: enqueue.target, from: enqueue))
        XCTAssertEqual(state.enqueued, [data[0].id,data[1].id])
        coordinator.removeSelected(); XCTAssertEqual(state.excluded, [data[2].id])
        coordinator.update(view(state, excluded: true), scroll: scroll)
        let recovery = try XCTUnwrap(coordinator.menu(2))
        XCTAssertEqual(recovery.items.map(\.title), ["恢复到音乐库"])
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(recovery.items[0].action), to: recovery.items[0].target, from: recovery.items[0]))
        XCTAssertEqual(state.restored, [data[2].id])
    }
    func testDragUsesOrderedNativeSelectionAndSkipsOfflineOrExcluded() throws {
        let state = LibrarySelectionFixture(), data = rows()
        let (coordinator, table, scroll) = setup(view(state))
        table.selectRowIndexes([0,2,3], byExtendingSelection: false)
        let item = try XCTUnwrap(coordinator.tableView(table, pasteboardWriterForRow: 0) as? NSPasteboardItem)
        let payload = try XCTUnwrap(item.data(forType: .init(LibraryQueueDrag.typeIdentifier)))
        let drag = try JSONDecoder().decode(LibraryQueueDrag.self, from: payload)
        XCTAssertEqual(drag.ids, [data[0].id,data[2].id])
        XCTAssertEqual(drag.revision, "revision")
        XCTAssertNil(coordinator.tableView(table, pasteboardWriterForRow: 3))
        coordinator.update(view(state, excluded: true), scroll: scroll)
        XCTAssertNil(coordinator.tableView(table, pasteboardWriterForRow: 0))
    }
    func testBulkDragCarriesSelectionOnceInsteadOfOneCompleteCopyPerRow() throws {
        let state = LibrarySelectionFixture(), data = rows(188)
        let (coordinator, table, scroll) = setup(view(state, rows: data))
        table.selectRowIndexes(IndexSet(data.indices), byExtendingSelection: false)
        var writers = 0, bytes = 0, payload: Data?
        let start = ContinuousClock.now
        for row in data.indices {
            autoreleasepool {
                guard let item = coordinator.tableView(table, pasteboardWriterForRow: row) as? NSPasteboardItem,
                      let value = item.data(forType: .init(LibraryQueueDrag.typeIdentifier)) else { return }
                writers += 1; bytes += value.count; payload = value
            }
        }
        print("BULK_DRAG rows=188 writers=\(writers) bytes=\(bytes) time=\(start.duration(to: .now))")
        XCTAssertEqual(writers, 1, "One native drag item must carry the whole batch; many writers multiply previews and decoding")
        let drag = try LibraryQueueDrag.decode(XCTUnwrap(payload))
        XCTAssertEqual(drag.ids, data.filter { $0.state.canPlay }.map(\.id))
        XCTAssertEqual(bytes, try drag.encoded().count, "The ordered selection is encoded and transported once")
        XCTAssertTrue(state.starts.isEmpty)
        withExtendedLifetime(scroll) {}
    }

    func testTenThousandSelectedRowsStillProduceOneOrderedPayload() throws {
        let state = LibrarySelectionFixture(), data = rows(10_000)
        let (coordinator, table, scroll) = setup(view(state, rows: data))
        table.selectRowIndexes(IndexSet(data.indices), byExtendingSelection: false)
        var payloads: [Data] = []
        let start = ContinuousClock.now
        for row in data.indices {
            autoreleasepool {
                if let item = coordinator.tableView(table, pasteboardWriterForRow: row) as? NSPasteboardItem,
                   let value = item.data(forType: .init(LibraryQueueDrag.typeIdentifier)) { payloads.append(value) }
            }
        }
        print("BULK_DRAG rows=10000 writers=\(payloads.count) bytes=\(payloads.reduce(0) { $0 + $1.count }) time=\(start.duration(to: .now))")
        XCTAssertEqual(payloads.count, 1)
        XCTAssertEqual(try LibraryQueueDrag.decode(XCTUnwrap(payloads.first)).ids, data.filter { $0.state.canPlay }.map(\.id))
        XCTAssertEqual(table.selectedRowIndexes.count, 10_000)
        withExtendedLifetime(scroll) {}
    }

    func testOfflineCarrierDoesNotDiscardPlayableMembersAndSingleOfflineCannotDrag() throws {
        let state = LibrarySelectionFixture(), data = Array(rows().reversed())
        let (coordinator, table, scroll) = setup(view(state, rows: data))
        table.selectRowIndexes([0,2], byExtendingSelection: false)
        let item = try XCTUnwrap(coordinator.tableView(table, pasteboardWriterForRow: 0) as? NSPasteboardItem)
        let payload = try XCTUnwrap(item.data(forType: .init(LibraryQueueDrag.typeIdentifier)))
        XCTAssertEqual(try LibraryQueueDrag.decode(payload).ids, [data[2].id])
        XCTAssertNil(coordinator.tableView(table, pasteboardWriterForRow: 2))
        table.selectRowIndexes([0], byExtendingSelection: false)
        XCTAssertNil(coordinator.tableView(table, pasteboardWriterForRow: 0))
        // An unselected row dragged directly still carries that song alone.
        let single = try XCTUnwrap(coordinator.tableView(table, pasteboardWriterForRow: 1) as? NSPasteboardItem)
        XCTAssertEqual(try LibraryQueueDrag.decode(XCTUnwrap(single.data(forType: .init(LibraryQueueDrag.typeIdentifier)))).ids, [data[1].id])
        withExtendedLifetime(scroll) {}
    }

    func testBatchPreviewHasBoundedSizeAndCanRenderWithoutSongArtwork() {
        for count in [2,188,10_000] {
            let image = BatchDragPreview.image(count: count)
            XCTAssertEqual(image.size, NSSize(width: 180, height: 40))
            XCTAssertNotNil(image.tiffRepresentation)
        }
    }

    func testOnlyPausedPlaybackUsesPauseSymbol() {
        XCTAssertEqual(PlaybackIndicator(state: .paused).symbol, "pause.fill")
        for state: PlaybackState in [.idle, .playing, .stopped, .ended, .failed] {
            XCTAssertNotEqual(PlaybackIndicator(state: state).symbol, "pause.fill")
            XCTAssertTrue(PlaybackIndicator(state: state).label.contains(state.rawValue))
        }
        XCTAssertEqual(PlaybackIndicator(state: .failed).symbol, "exclamationmark.triangle.fill")
    }

    func testPausedToFailedRefreshesMarkerWithoutReloadingOrLosingSelection() throws {
        let selection = LibrarySelectionFixture(), data = rows()
        selection.selection = [data[2].id]
        let (coordinator, table, scroll) = setup(view(selection, current: data[0].id, playbackState: .paused))
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? LibrarySongCell)
        let cover = cell.imageView?.image
        let reloads = table.reloads
        coordinator.update(view(selection, current: data[0].id, playbackState: .failed), scroll: scroll)
        XCTAssertTrue(cell.subviews.compactMap { ($0 as? NSImageView)?.toolTip }.contains("当前歌曲，播放失败"))
        XCTAssertEqual(table.reloads, reloads)
        XCTAssertEqual(table.selectedRowIndexes, [2])
        XCTAssertTrue(cell.imageView?.image === cover)
        XCTAssertTrue(selection.starts.isEmpty)
    }

    func testPlaybackMarkerDoesNotRecreateArtworkOrInterceptRowClicks() throws {
        let state = LibrarySelectionFixture()
        let (coordinator, table, scroll) = setup(view(state))
        let title = try XCTUnwrap(table.tableColumns.first)
        let cell = try XCTUnwrap(coordinator.tableView(table, viewFor: title, row: 0) as? LibrarySongCell)
        let image = try XCTUnwrap(cell.imageView?.image)
        cell.setMarker(current: true, state: .playing)
        cell.setMarker(current: true, state: .paused)
        cell.configure(rows()[0])
        XCTAssertTrue(cell.imageView?.image === image)
        XCTAssertNil(cell.hitTest(.zero))
        XCTAssertEqual(cell.textField?.stringValue, "歌曲0")
        withExtendedLifetime(scroll) {}
    }
}

@MainActor
private final class LibrarySelectionFixture {
    var selection: Set<String> = []
    var published: Set<String> = []
    var order = [LibraryTableData.titleOrder]
    var starts: [(String,Set<String>)] = []
    var selectionWhenPlaying: Set<String> = []
    var enqueued: Set<String> = [], excluded: Set<String> = [], restored: Set<String> = []
    var deferWrite = false
}
@MainActor
private final class LibraryCountingTable: LibraryNativeTable {
    var reloads = 0
    var clicked = -1
    override var clickedRow: Int { clicked }
    override func reloadData() { reloads += 1; super.reloadData() }
}

extension MusicLibraryTableTests {
    func testInfoMenuInspectsClickedOfflineTrackWithoutPlayingOrChangingQueue() throws {
        let state = LibrarySelectionFixture()
        var parent = view(state, current: rows()[0].id)
        var info: SongInformation?
        parent.showInfo = { info = $0 }
        let (coordinator, table, scroll) = setup(parent)
        defer { withExtendedLifetime(scroll) {} }
        table.selectRowIndexes([0, 1], byExtendingSelection: false)
        XCTAssertNil(coordinator.menu(1)?.item(withTitle: "歌曲信息…"))
        let action = try XCTUnwrap(coordinator.menu(3)?.item(withTitle: "歌曲信息…"))
        table.selectRowIndexes([0], byExtendingSelection: false)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(action.action), to: action.target, from: action))
        XCTAssertEqual(info?.title, "歌曲3")
        XCTAssertEqual(info?.id, rows()[3].id)
        XCTAssertTrue(state.starts.isEmpty)
        XCTAssertTrue(state.enqueued.isEmpty)
    }
}

extension MusicLibraryTableTests {
    func testChangingTableAppearanceKeepsSelectionAndUpdatesNativeCells() throws {
        let state = LibrarySelectionFixture(), data = rows()
        state.selection = [data[1].id, data[3].id]
        let parent = view(state, rows: data)
        let (coordinator, table, scroll) = setup(parent)
        let style = InterfaceStyle(size: .large, density: .spacious)
        coordinator.update(parent, scroll: scroll, style: style)
        XCTAssertEqual(table.rowHeight, style.rowHeight)
        XCTAssertEqual(table.selectedRowIndexes, [1, 3])
        for column in table.tableColumns {
            let cell = try XCTUnwrap(coordinator.tableView(table, viewFor: column, row: 3) as? NSTableCellView)
            XCTAssertEqual(cell.textField?.font?.pointSize, style.size.points)
        }
        XCTAssertTrue(state.starts.isEmpty)
    }
}
