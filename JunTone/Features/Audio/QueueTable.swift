import AppKit
import SwiftUI

/// A small AppKit boundary for local, native row dragging and insertion feedback.
struct QueueTable: NSViewRepresentable {
    let model: PlaybackModel
    let library: MusicLibrarySnapshot
    let showInfo: (SongInformation) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = QueueNativeTable()
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("queue")))
        table.headerView = nil
        table.rowHeight = 50
        table.intercellSpacing = .zero
        table.style = .inset
        table.backgroundColor = .clear
        table.autoresizingMask = [.width]
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.playClicked)
        table.registerForDraggedTypes([Coordinator.dragType, Coordinator.libraryDragType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        table.makeMenu = { [weak coordinator = context.coordinator] row in coordinator?.menu(row: row) }
        table.playSelection = { [weak coordinator = context.coordinator] in coordinator?.playSelected() }
        table.removeSelection = { [weak coordinator = context.coordinator] in coordinator?.removeSelected() }
        context.coordinator.table = table
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.showInfo = showInfo
        context.coordinator.update(model: model, library: library, scroll: scroll, style: context.environment.interfaceStyle)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        static let dragType = NSPasteboard.PasteboardType("com.juntone.queue-order")
        static let libraryDragType = NSPasteboard.PasteboardType(LibraryQueueDrag.typeIdentifier)
        weak var table: NSTableView?
        var showInfo: ((SongInformation) -> Void)?
        private var model: PlaybackModel
        private var style = InterfaceStyle()
        private var tracks: [LibraryTrack] = []
        private var library = MusicLibrarySnapshot()
        private var queueID: UUID?
        private var currentID: String?
        private var playbackState: PlaybackState = .idle
        init(model: PlaybackModel) { self.model = model }

        func update(model: PlaybackModel, library: MusicLibrarySnapshot, scroll: NSScrollView, style: InterfaceStyle = InterfaceStyle()) {
            guard let table else { return }
            self.model = model
            let replaced = queueID != model.queueID
            let restyle = self.style != style
            let changed = restyle || replaced || tracks != model.queue.tracks || currentID != model.selectedTrack?.id || playbackState != model.snapshot.state || self.library.folders != library.folders
            guard changed else { return }
            let selected = Set(table.selectedRowIndexes.compactMap { tracks.indices.contains($0) ? tracks[$0].id : nil })
            let origin = scroll.contentView.bounds.origin
            let oldIDs = tracks.map(\.id)
            let oldCurrentID = currentID
            let indicatorsChanged = currentID != model.selectedTrack?.id || playbackState != model.snapshot.state
            let libraryChanged = self.library.folders != library.folders
            tracks = model.queue.tracks
            self.library = library
            queueID = model.queueID
            currentID = model.selectedTrack?.id
            playbackState = model.snapshot.state
            let ids = tracks.map(\.id)
            self.style = style
            if restyle || replaced { table.rowHeight = style.queueHeight }
            if replaced || libraryChanged || restyle {
                table.reloadData()
            } else if oldIDs == ids {
                // Playback indicators change at most two cells, never the whole queue.
                let marked = IndexSet(tracks.indices.filter { tracks[$0].id == currentID || tracks[$0].id == oldCurrentID })
                if !marked.isEmpty { table.reloadData(forRowIndexes: marked, columnIndexes: [0]) }
            } else {
                let oldSet = Set(oldIDs), newSet = Set(ids)
                if oldIDs.filter({ newSet.contains($0) }) == ids.filter({ oldSet.contains($0) }) {
                    // Insert/remove keeps surviving row views (and their decoded artwork).
                    let removed = IndexSet(oldIDs.indices.filter { !newSet.contains(oldIDs[$0]) })
                    let inserted = IndexSet(ids.indices.filter { !oldSet.contains(ids[$0]) })
                    table.beginUpdates()
                    if !removed.isEmpty { table.removeRows(at: removed, withAnimation: []) }
                    if !inserted.isEmpty { table.insertRows(at: inserted, withAnimation: []) }
                    table.endUpdates()
                    if indicatorsChanged {
                        let marked = IndexSet(tracks.indices.filter { tracks[$0].id == currentID || tracks[$0].id == oldCurrentID })
                        if !marked.isEmpty { table.reloadData(forRowIndexes: marked, columnIndexes: [0]) }
                    }
                } else { table.reloadData() } // Explicit manual reorder.
            }
            table.selectRowIndexes(IndexSet(tracks.indices.filter { !replaced && selected.contains(tracks[$0].id) }), byExtendingSelection: false)
            if replaced, let index = tracks.firstIndex(where: { $0.id == currentID }) { table.scrollRowToVisible(index) }
            else { scroll.contentView.scroll(to: origin); scroll.reflectScrolledClipView(scroll.contentView) }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { tracks.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard tracks.indices.contains(row) else { return nil }
            let track = tracks[row]
            let content = QueueCell(style: style, track: track, metadata: library.metadata[track.id] ?? TrackMetadata(), current: currentID == track.id, playbackState: playbackState)
            let identifier = NSUserInterfaceItemIdentifier("queue-cell")
            if let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? QueueCellHost {
                cell.rootView = content
                return cell
            }
            let cell = QueueCellHost(rootView: content)
            cell.identifier = identifier
            return cell
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard tracks.indices.contains(row), let queueID else { return nil }
            do {
                let item = NSPasteboardItem()
                let drag = QueueDrag(queueID: queueID, order: tracks.map(\.id), moving: [tracks[row].id])
                item.setData(try drag.encoded(), forType: Self.dragType)
                return item
            } catch { AppLog.audio.error("Could not prepare queue drag"); return nil }
        }

        private func payload(_ info: any NSDraggingInfo) -> QueueDrag? {
            guard info.draggingSource != nil, let queueID, queueID == model.queueID,
                  tracks == model.queue.tracks,
                  let items = info.draggingPasteboard.pasteboardItems, !items.isEmpty else { return nil }
            var moving: Set<String> = []
            for item in items {
                guard let data = item.data(forType: Self.dragType), let drag = try? QueueDrag.decode(data),
                      drag.queueID == queueID, drag.order == tracks.map(\.id) else { return nil }
                moving.formUnion(drag.moving)
            }
            return QueueDrag(queueID: queueID, order: tracks.map(\.id), moving: moving)
        }

        private func libraryTracks(_ info: any NSDraggingInfo) -> [LibraryTrack]? {
            guard info.draggingSource != nil, queueID == model.queueID, tracks == model.queue.tracks,
                  let items = info.draggingPasteboard.pasteboardItems, !items.isEmpty else { return nil }
            var result: [LibraryTrack] = []
            var seen: Set<String> = []
            for item in items {
                guard let data = item.data(forType: Self.libraryDragType),
                      let drag = try? LibraryQueueDrag.decode(data), let tracks = drag.tracks(in: library) else { return nil }
                result.append(contentsOf: tracks.filter { seen.insert($0.id).inserted })
            }
            let existing = Set(tracks.map(\.id))
            let additions = result.filter { !existing.contains($0.id) }
            return additions.isEmpty ? nil : additions
        }

        func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
            guard (0...tracks.count).contains(row) else { return [] }
            let operation: NSDragOperation
            if payload(info)?.offsets(to: row) != nil { operation = .move }
            else if libraryTracks(info) != nil { operation = .copy }
            else { return [] }
            tableView.setDropRow(row, dropOperation: .above)
            return operation
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
            if let drag = payload(info), let offsets = drag.offsets(to: row) {
                return model.moveQueue(fromOffsets: offsets, toOffset: row, expectedIDs: drag.order, queueID: drag.queueID)
            }
            guard let additions = libraryTracks(info) else { return false }
            return model.enqueue(additions, at: row, bookmarks: library.playbackBookmarks) > 0
        }

        @objc func playClicked() {
            guard let row = table?.clickedRow, tracks.indices.contains(row) else { return }
            model.playQueuedTrack(tracks[row].id)
        }
        func playSelected() {
            guard let row = table?.selectedRow, tracks.indices.contains(row) else { return }
            model.playQueuedTrack(tracks[row].id)
        }

        func removeSelected() {
            guard let table, let queueID else { return }
            let ids = Set(table.selectedRowIndexes.compactMap { tracks.indices.contains($0) ? tracks[$0].id : nil })
            model.removeFromQueue(ids, expectedIDs: tracks.map(\.id), queueID: queueID)
        }

        func menu(row: Int) -> NSMenu? {
            guard tracks.indices.contains(row), let table, let queueID else { return nil }
            if !table.selectedRowIndexes.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
            let ids = tracks.map(\.id)
            let selected = Set(table.selectedRowIndexes.map { tracks[$0].id })
            let menu = NSMenu()
            menu.autoenablesItems = false
            if selected.count == 1, let showInfo {
                let track = tracks[row]
                let tags = library.metadata[track.id] ?? TrackMetadata()
                menu.addItem(item("歌曲信息…") { showInfo(SongInformation(track: track, metadata: tags)) })
                menu.addItem(.separator())
            }
            menu.addItem(item("从队列移除") { [weak self] in
                self?.model.removeFromQueue(selected, expectedIDs: ids, queueID: queueID)
            })
            return menu
        }

        private func item(_ title: String, enabled: Bool = true, action: @escaping () -> Void) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(runMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            item.representedObject = QueueMenuAction(action)
            return item
        }
        @objc private func runMenuItem(_ item: NSMenuItem) { (item.representedObject as? QueueMenuAction)?.action() }
    }
}

@MainActor
private final class QueueMenuAction {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
}

@MainActor
private final class QueueNativeTable: NSTableView {
    var makeMenu: ((Int) -> NSMenu?)?
    var playSelection: (() -> Void)?
    var removeSelection: (() -> Void)?
    override func menu(for event: NSEvent) -> NSMenu? {
        makeMenu?(row(at: convert(event.locationInWindow, from: nil)))
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { playSelection?() }
        else if (event.keyCode == 51 || event.keyCode == 117), event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty { removeSelection?() }
        else { super.keyDown(with: event) }
    }
}

/// Cells only display content; the native table owns mouse selection and dragging.
@MainActor
private final class QueueCellHost: NSHostingView<QueueCell> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct QueueCell: View {
    let style: InterfaceStyle
    let track: LibraryTrack
    let metadata: TrackMetadata
    let current: Bool
    let playbackState: PlaybackState
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
            AlbumArtwork(data: metadata.artwork, size: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(metadata.displayTitle(for: track)).font(style.body).lineLimit(1)
                Text(metadata.displayArtist).font(style.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if current { Image(systemName: PlaybackIndicator(state: playbackState).symbol).font(.caption).foregroundStyle(Color.accentColor).accessibilityLabel(PlaybackIndicator(state: playbackState).label) }
        }
        .padding(.horizontal, 6).frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
