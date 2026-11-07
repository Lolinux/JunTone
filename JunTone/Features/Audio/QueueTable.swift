import AppKit
import SwiftUI

/// A small AppKit boundary for local, native row dragging and insertion feedback.
struct QueueTable: NSViewRepresentable {
    let model: PlaybackModel
    let library: MusicLibrarySnapshot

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
        table.registerForDraggedTypes([Coordinator.dragType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        table.makeMenu = { [weak coordinator = context.coordinator] row in coordinator?.menu(row: row) }
        table.playSelection = { [weak coordinator = context.coordinator] in coordinator?.playSelected() }
        context.coordinator.table = table
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(model: model, library: library, scroll: scroll)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        static let dragType = NSPasteboard.PasteboardType("com.juntone.queue-order")
        weak var table: NSTableView?
        private var model: PlaybackModel
        private var tracks: [LibraryTrack] = []
        private var library = MusicLibrarySnapshot()
        private var queueID: UUID?
        private var currentID: String?
        private var isPlaying = false
        init(model: PlaybackModel) { self.model = model }

        func update(model: PlaybackModel, library: MusicLibrarySnapshot, scroll: NSScrollView) {
            guard let table else { return }
            self.model = model
            let replaced = queueID != model.queueID
            let changed = replaced || tracks != model.queue.tracks || currentID != model.selectedTrack?.id || isPlaying != (model.snapshot.state == .playing) || self.library.revision != library.revision
            guard changed else { return }
            let selected = Set(table.selectedRowIndexes.compactMap { tracks.indices.contains($0) ? tracks[$0].id : nil })
            let origin = scroll.contentView.bounds.origin
            tracks = model.queue.tracks
            self.library = library
            queueID = model.queueID
            currentID = model.selectedTrack?.id
            isPlaying = model.snapshot.state == .playing
            table.reloadData()
            table.selectRowIndexes(IndexSet(tracks.indices.filter { !replaced && selected.contains(tracks[$0].id) }), byExtendingSelection: false)
            if replaced, let index = tracks.firstIndex(where: { $0.id == currentID }) { table.scrollRowToVisible(index) }
            else { scroll.contentView.scroll(to: origin); scroll.reflectScrolledClipView(scroll.contentView) }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { tracks.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard tracks.indices.contains(row) else { return nil }
            let track = tracks[row]
            let content = QueueCell(track: track, metadata: library.metadata[track.id] ?? TrackMetadata(), current: currentID == track.id, playing: isPlaying)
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
            guard info.draggingSource != nil, let queueID,
                  let items = info.draggingPasteboard.pasteboardItems, !items.isEmpty else { return nil }
            var moving: Set<String> = []
            for item in items {
                guard let data = item.data(forType: Self.dragType), let drag = try? QueueDrag.decode(data),
                      drag.queueID == queueID, drag.order == tracks.map(\.id) else { return nil }
                moving.formUnion(drag.moving)
            }
            return QueueDrag(queueID: queueID, order: tracks.map(\.id), moving: moving)
        }

        func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
            guard payload(info)?.offsets(to: row) != nil else { return [] }
            tableView.setDropRow(row, dropOperation: .above)
            return .move
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
            guard let drag = payload(info), let offsets = drag.offsets(to: row) else { return false }
            return model.moveQueue(fromOffsets: offsets, toOffset: row, expectedIDs: drag.order, queueID: drag.queueID)
        }

        @objc func playClicked() {
            guard let row = table?.clickedRow, tracks.indices.contains(row) else { return }
            model.playQueuedTrack(tracks[row].id)
        }
        func playSelected() {
            guard let row = table?.selectedRow, tracks.indices.contains(row) else { return }
            model.playQueuedTrack(tracks[row].id)
        }

        func menu(row: Int) -> NSMenu? {
            guard tracks.indices.contains(row), let table, let queueID else { return nil }
            if !table.selectedRowIndexes.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
            let offsets = table.selectedRowIndexes, ids = tracks.map(\.id), playID = tracks[row].id
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.addItem(item("播放") { [weak self] in
                guard self?.model.queueID == queueID else { return }
                self?.model.playQueuedTrack(playID)
            })
            menu.addItem(.separator())
            menu.addItem(item("上移", enabled: offsets.first.map { $0 > 0 } ?? false) { [weak self] in
                guard let first = offsets.first else { return }
                self?.model.moveQueue(fromOffsets: offsets, toOffset: first - 1, expectedIDs: ids, queueID: queueID)
            })
            menu.addItem(item("下移", enabled: offsets.last.map { $0 + 1 < tracks.count } ?? false) { [weak self] in
                guard let last = offsets.last else { return }
                self?.model.moveQueue(fromOffsets: offsets, toOffset: last + 2, expectedIDs: ids, queueID: queueID)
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
    override func menu(for event: NSEvent) -> NSMenu? {
        makeMenu?(row(at: convert(event.locationInWindow, from: nil)))
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { playSelection?() }
        else { super.keyDown(with: event) }
    }
}

/// Cells only display content; the native table owns mouse selection and dragging.
@MainActor
private final class QueueCellHost: NSHostingView<QueueCell> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct QueueCell: View {
    let track: LibraryTrack
    let metadata: TrackMetadata
    let current: Bool
    let playing: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
            AlbumArtwork(data: metadata.artwork, size: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(metadata.displayTitle(for: track)).lineLimit(1)
                Text(metadata.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if current { Image(systemName: playing ? "speaker.wave.2.fill" : "pause.fill").font(.caption).foregroundStyle(Color.accentColor).accessibilityLabel("当前歌曲") }
        }
        .padding(.horizontal, 6).frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
