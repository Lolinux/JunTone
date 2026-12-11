import AppKit
import SwiftUI

/// AppKit commits selection before dispatching activation. Playback ticks only
/// update the two affected markers, never reload the table or its selection.
struct MusicLibraryNativeTable: NSViewRepresentable {
    let parent: MusicLibraryTable
    func makeCoordinator() -> Coordinator { Coordinator(parent) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.makeScrollView() }
    func updateNSView(_ scroll: NSScrollView, context: Context) { context.coordinator.update(parent, scroll: scroll, style: context.environment.interfaceStyle) }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private var parent: MusicLibraryTable
        private var style = InterfaceStyle()
        private var rows: [LibraryTableRow] = []
        private var initialized = false
        private var applying = false
        private var acceptedSelection: Set<String>
        private var pendingSelection: Set<String>?
        private var preparedDragCount = 0
        private(set) weak var table: NSTableView?
        init(_ parent: MusicLibraryTable) { self.parent = parent; acceptedSelection = parent.selection }

        func makeScrollView(table: LibraryNativeTable = LibraryNativeTable()) -> NSScrollView {
            self.table = table
            table.rowHeight = 44; table.intercellSpacing = .zero
            table.style = .inset; table.backgroundColor = .clear
            table.autoresizingMask = [.width]
            table.allowsMultipleSelection = true
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            table.dataSource = self; table.delegate = self
            table.target = self; table.doubleAction = #selector(playClicked)
            table.setDraggingSourceOperationMask(.copy, forLocal: true)
            table.setDraggingSourceOperationMask([], forLocal: false)
            table.makeMenu = { [weak self] in self?.menu($0) }
            table.activate = { [weak self] in self?.playSelected() }
            table.remove = { [weak self] in self?.removeSelected() }
            let scroll = NSScrollView()
            scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true; scroll.drawsBackground = false
            return scroll
        }

        func update(_ parent: MusicLibraryTable, scroll: NSScrollView, style: InterfaceStyle = InterfaceStyle()) {
            #if DEBUG
            let updateStarted = ProcessInfo.processInfo.systemUptime
            defer {
                let elapsed = (ProcessInfo.processInfo.systemUptime - updateStarted) * 1000
                if elapsed >= 5 { AppLog.library.debug("Library update; ms=\(elapsed) selected=\(parent.selection.count)") }
            }
            #endif
            let old = self.parent
            self.parent = parent
            guard let table else { return }
            applying = true
            defer { applying = false }
            if !initialized || old.showSource != parent.showSource || old.showSequence != parent.showSequence { configureColumns(table) }
            let restyle = self.style != style
            self.style = style
            if restyle || !initialized || old.showSource != parent.showSource || old.showSequence != parent.showSequence {
                table.rowHeight = style.rowHeight
                for column in table.tableColumns {
                    column.headerCell.font = .systemFont(ofSize: style.size.points - 1, weight: .medium)
                }
                table.headerView?.needsDisplay = true
            }
            if table.sortDescriptors != descriptors(parent.sortOrder) { table.sortDescriptors = descriptors(parent.sortOrder) }
            if !initialized || restyle || rows != parent.rows {
                let origin = scroll.contentView.bounds.origin
                (table as? LibraryNativeTable)?.cancelClickSelection()
                rows = parent.rows
                table.reloadData()
                scroll.contentView.scroll(to: origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            } else if old.currentTrackID != parent.currentTrackID || old.playbackState != parent.playbackState {
                for index in rows.indices where rows[index].id == old.currentTrackID || rows[index].id == parent.currentTrackID {
                    (table.view(atColumn: 0, row: index, makeIfNecessary: false) as? LibrarySongCell)?
                        .setMarker(current: rows[index].id == parent.currentTrackID, state: parent.playbackState)
                }
            }
            // A playback update can arrive before SwiftUI acknowledges the native
            // selection write. Do not let that old echo undo the user's click.
            let incoming = parent.selection
            if incoming == pendingSelection { pendingSelection = nil; acceptedSelection = incoming }
            else if pendingSelection == nil || incoming != acceptedSelection {
                pendingSelection = nil; acceptedSelection = incoming
            }
            let desired = pendingSelection ?? acceptedSelection
            let indexes = IndexSet(rows.indices.filter { desired.contains(rows[$0].id) })
            if table.selectedRowIndexes != indexes {
                (table as? LibraryNativeTable)?.cancelClickSelection()
                table.selectRowIndexes(indexes, byExtendingSelection: false)
            }
            initialized = true
        }

        private func configureColumns(_ table: NSTableView) {
            let columns = [("title", "标题", 260.0), ("artist", "艺术家", 150.0), ("album", "专辑", 160.0)]
                + (parent.showSequence ? [("sequence", "曲序", 64.0)] : [])
                + (parent.showSource ? [("source", "来源", 140.0)] : [])
            for column in table.tableColumns where !columns.contains(where: { $0.0 == column.identifier.rawValue }) { table.removeTableColumn(column) }
            for (id, title, width) in columns where !table.tableColumns.contains(where: { $0.identifier.rawValue == id }) {
                let column = NSTableColumn(identifier: .init(id))
                column.title = title; column.width = width; column.minWidth = id == "title" ? 180 : (id == "sequence" ? 50 : 100)
                if id == "sequence" { column.maxWidth = 86 }
                column.headerCell = LibraryHeaderCell(title, inset: id == "title" ? 64 : 6)
                column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true, selector: #selector(NSString.localizedStandardCompare(_:)))
                table.addTableColumn(column)
            }
        }
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard rows.indices.contains(row), let id = tableColumn?.identifier else { return nil }
            let value = rows[row]
            if id.rawValue == "title" {
                let cell = tableView.makeView(withIdentifier: id, owner: nil) as? LibrarySongCell ?? LibrarySongCell()
                cell.identifier = id; cell.configure(value, size: style.size.points)
                cell.setMarker(current: value.id == parent.currentTrackID, state: parent.playbackState)
                return cell
            }
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? LibraryTextCell ?? LibraryTextCell()
            cell.identifier = id
            cell.textField?.font = .systemFont(ofSize: style.size.points)
            switch id.rawValue {
            case "artist": cell.configure(value.artist)
            case "album": cell.configure(value.album)
            case "sequence": cell.configure(value.sequenceLabel)
            default: cell.configure(value.source + (value.state.canPlay ? "" : "（\(value.state.title)）"))
            }
            return cell
        }
        private var selected: Set<String> {
            Set(table?.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil } ?? [])
        }
        private func publishSelection() {
            let ids = selected
            if parent.selection != ids { pendingSelection = ids; parent.selection = ids }
        }
        func tableViewSelectionDidChange(_ notification: Notification) {
            #if DEBUG
            let start = ProcessInfo.processInfo.systemUptime
            #endif
            // Empty rows during background preparation are a view transition,
            // not a user deselection. AppKit may deliver this after reloadData.
            if !applying && !(parent.isPreparing && rows.isEmpty) { publishSelection() }
            #if DEBUG
            AppLog.library.debug("Library selection published; count=\(self.table?.selectedRowIndexes.count ?? 0) ms=\((ProcessInfo.processInfo.systemUptime - start) * 1000)")
            #endif
        }
        @objc func playClicked() {
            guard let table, rows.indices.contains(table.clickedRow) else { return }
            let row = table.clickedRow
            if !table.selectedRowIndexes.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
            publishSelection()
            activate(rows[row].id, ids: selected)
        }
        func playSelected() {
            guard let first = LibraryTableData.playable(rows, selected: selected).first else { return }
            activate(first.id, ids: selected)
        }
        private func activate(_ id: String, ids: Set<String>) {
            guard !parent.isExcluded, rows.contains(where: { $0.id == id && $0.state.canPlay }) else { return }
            parent.play(id, ids)
        }
        func removeSelected() {
            guard !parent.isExcluded, !parent.isWorking, !selected.isEmpty else { return }
            parent.exclude(selected)
        }
        func menu(_ row: Int) -> NSMenu? {
            guard let table, rows.indices.contains(row) else { return nil }
            if !table.selectedRowIndexes.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
            publishSelection()
            let ids = selected
            let menu = NSMenu(); menu.autoenablesItems = false
            if parent.isExcluded {
                menu.addItem(item("恢复到音乐库", enabled: !parent.isWorking) { [weak self] in self?.parent.restore(ids) })
            } else {
                let first = LibraryTableData.playable(rows, selected: ids).first
                menu.addItem(item(ids.count > 1 ? "播放所选" : "播放", enabled: first != nil) { [weak self] in
                    if let first { self?.activate(first.id, ids: ids) }
                })
                menu.addItem(item("加入队列", enabled: first != nil) { [weak self] in self?.parent.enqueue(ids) })
                let lists = NSMenu(); lists.autoenablesItems = false
                for playlist in parent.playlists {
                    lists.addItem(item(playlist.name, enabled: !parent.playlistWorking) { [weak self] in self?.parent.addToPlaylist(playlist.id, ids) })
                }
                let add = NSMenuItem(title: "添加到播放列表", action: nil, keyEquivalent: "")
                add.submenu = lists; add.isEnabled = !parent.playlistWorking && !parent.playlists.isEmpty
                menu.addItem(add)
                if ids.count == 1, let showInfo = parent.showInfo {
                    let target = rows[row]
                    menu.addItem(item("歌曲信息…", enabled: true) {
                        showInfo(SongInformation(track: target.track, metadata: target.metadata))
                    })
                }
                menu.addItem(.separator())
                menu.addItem(item("从音乐库排除…", enabled: !parent.isWorking) { [weak self] in self?.parent.exclude(ids) })
            }
            return menu
        }
        private func item(_ title: String, enabled: Bool, action: @escaping () -> Void) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(runItem(_:)), keyEquivalent: "")
            item.target = self; item.isEnabled = enabled; item.representedObject = LibraryMenuAction(action)
            return item
        }
        @objc private func runItem(_ item: NSMenuItem) { (item.representedObject as? LibraryMenuAction)?.action() }
        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            (tableView as? LibraryNativeTable)?.cancelClickSelection()
            AppLog.library.debug("Library drag session began; items=\(rowIndexes.count) tracks=\(self.preparedDragCount)")
            BatchDragPreview.apply(to: session, in: tableView, screenPoint: screenPoint, count: preparedDragCount)
        }
        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            AppLog.library.debug("Library drag session ended; operation=\(operation.rawValue)")
            preparedDragCount = 0
        }
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard !parent.isExcluded, rows.indices.contains(row) else { return nil }
            let indexes = tableView.selectedRowIndexes
            let draggingSelection = indexes.contains(row)
            // NSTableView asks once per selected row. Only the first row offers
            // a writer; its payload still carries every playable selected ID.
            // This avoids N encodes of N IDs and N native preview items.
            guard !draggingSelection || indexes.first == row else { return nil }
            let moving = draggingSelection ? indexes : IndexSet(integer: row)
            let ids = moving.compactMap { index in
                rows.indices.contains(index) && rows[index].state.canPlay ? rows[index].id : nil
            }
            preparedDragCount = ids.count
            guard !ids.isEmpty else { return nil }
            AppLog.library.debug("Library drag prepared; tracks=\(ids.count)")
            do {
                let item = NSPasteboardItem()
                item.setData(try LibraryQueueDrag(revision: parent.libraryRevision, ids: ids).encoded(), forType: .init(LibraryQueueDrag.typeIdentifier))
                return item
            } catch { AppLog.audio.error("Could not prepare library drag"); return nil }
        }
        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !applying else { return }
            let order = tableView.sortDescriptors.compactMap { descriptor -> KeyPathComparator<LibraryTableRow>? in
                guard var comparator = Self.keys.first(where: { $0.0 == descriptor.key })?.1 else { return nil }
                comparator.order = descriptor.ascending ? .forward : .reverse
                return comparator
            }
            if !order.isEmpty, parent.sortOrder != order { parent.sortOrder = order }
        }
        private static let keys: [(String, KeyPathComparator<LibraryTableRow>)] = [
            ("title", LibraryTableData.titleOrder),
            ("artist", KeyPathComparator(\LibraryTableRow.artist, comparator: .localizedStandard)),
            ("album", KeyPathComparator(\LibraryTableRow.album, comparator: .localizedStandard)),
            ("sequence", LibraryTableData.sequenceOrder),
            ("source", KeyPathComparator(\LibraryTableRow.source, comparator: .localizedStandard))
        ]
        private func descriptors(_ order: [KeyPathComparator<LibraryTableRow>]) -> [NSSortDescriptor] {
            order.compactMap { comparator in
                guard let key = Self.keys.first(where: { var candidate = $0.1; candidate.order = comparator.order; return candidate == comparator })?.0 else { return nil }
                return NSSortDescriptor(key: key, ascending: comparator.order == .forward, selector: #selector(NSString.localizedStandardCompare(_:)))
            }
        }
    }
}

@MainActor
private final class LibraryMenuAction {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
}
@MainActor
class LibraryNativeTable: NSTableView {
    var makeMenu: ((Int) -> NSMenu?)?
    var activate: (() -> Void)?
    var remove: (() -> Void)?
    private var clickSelection = LibraryClickSelection()
    func cancelClickSelection() { clickSelection.cancel() }
    override func mouseDown(with event: NSEvent) {
        #if DEBUG
        let start = ProcessInfo.processInfo.systemUptime
        AppLog.library.debug("Library mouse begin; ageMs=\((start - event.timestamp) * 1000) count=\(self.selectedRowIndexes.count) clicks=\(event.clickCount)")
        #endif
        let clicked = row(at: convert(event.locationInWindow, from: nil))
        if let restore = clickSelection.begin(row: clicked, selection: selectedRowIndexes, clickCount: event.clickCount,
                                              timestamp: event.timestamp, doubleClickInterval: NSEvent.doubleClickInterval,
                                              unmodified: event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty) {
            selectRowIndexes(restore, byExtendingSelection: false)
        }
        super.mouseDown(with: event)
        let release = NSApp.currentEvent
        let releasedRow = release?.type == .leftMouseUp && release?.window === window
            ? release.map { row(at: convert($0.locationInWindow, from: nil)) } : nil
        if let collapse = clickSelection.end(releasedRow: releasedRow), collapse != selectedRowIndexes {
            selectRowIndexes(collapse, byExtendingSelection: false)
        }
        #if DEBUG
        AppLog.library.debug("Library mouse end; elapsedMs=\((ProcessInfo.processInfo.systemUptime - start) * 1000) count=\(self.selectedRowIndexes.count)")
        #endif
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        cancelClickSelection()
        return makeMenu?(row(at: convert(event.locationInWindow, from: nil)))
    }
    override func keyDown(with event: NSEvent) {
        cancelClickSelection()
        if [36,76].contains(event.keyCode) { activate?() }
        else if [51,117].contains(event.keyCode), event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty { remove?() }
        else { super.keyDown(with: event) }
    }
}
