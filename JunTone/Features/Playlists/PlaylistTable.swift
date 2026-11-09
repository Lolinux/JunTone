import AppKit
import SwiftUI

struct PlaylistOrderDrag: Codable {
    static let type = NSPasteboard.PasteboardType("com.juntone.saved-playlist-order")
    let playlistID: String
    let revision: String
    let order: [String]
    let moving: Set<String>

    func reordered(_ playlist: SavedPlaylist, to row: Int) -> [String]? {
        guard playlist.id == playlistID, playlist.revision == revision,
              playlist.items.map(\.id) == order else { return nil }
        return playlist.moving(moving, to: row)
    }
}

/// Native selection, Return/double-click and insertion-boundary dragging. Saved
/// order is the only order here; library column sorting remains independent.
struct PlaylistTable: NSViewRepresentable {
    let playlist: SavedPlaylist
    let library: MusicLibrarySnapshot
    let model: PlaylistModel
    let currentID: String?
    let isPlaying: Bool
    let play: (String) -> Void
    let enqueue: (Set<String>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let table = PlaylistNativeTable()
        for (id, title, width) in [("number", "", 32.0), ("title", "标题", 260), ("artist", "艺术家", 140), ("album", "专辑", 160)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title; column.width = width
            column.minWidth = id == "number" ? 32 : id == "title" ? 160 : 90
            if id == "number" { column.maxWidth = 48 }
            table.addTableColumn(column)
        }
        table.rowHeight = 44
        table.intercellSpacing = .zero
        table.style = .inset
        table.backgroundColor = .clear
        table.autoresizingMask = [.width]
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = context.coordinator; table.delegate = context.coordinator
        table.target = context.coordinator; table.doubleAction = #selector(Coordinator.playClicked)
        table.registerForDraggedTypes([PlaylistOrderDrag.type, .init(LibraryQueueDrag.typeIdentifier)])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        table.makeMenu = { [weak coordinator = context.coordinator] row in coordinator?.menu(row) }
        table.activate = { [weak coordinator = context.coordinator] in coordinator?.playSelected() }
        table.remove = { [weak coordinator = context.coordinator] in coordinator?.removeSelected() }
        context.coordinator.table = table
        let scroll = NSScrollView()
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true; scroll.drawsBackground = false
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) { context.coordinator.update(self, scroll: scroll) }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var table: NSTableView?
        private var parent: PlaylistTable
        private var rows: [PlaylistRow] = []
        private var initialized = false
        init(_ parent: PlaylistTable) { self.parent = parent }
        func update(_ parent: PlaylistTable, scroll: NSScrollView) {
            let old = self.parent
            let changed = !initialized || old.playlist != parent.playlist || old.library.revision != parent.library.revision || old.library.folders != parent.library.folders
            self.parent = parent
            guard let table else { return }
            if changed {
                let selected = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
                let origin = scroll.contentView.bounds.origin
                rows = PlaylistRow.rows(parent.playlist, in: parent.library)
                table.reloadData()
                let keepSelection = old.playlist.id == parent.playlist.id
                table.selectRowIndexes(IndexSet(rows.indices.filter { keepSelection && selected.contains(rows[$0].id) }), byExtendingSelection: false)
                scroll.contentView.scroll(to: keepSelection ? origin : .zero)
                scroll.reflectScrolledClipView(scroll.contentView)
                initialized = true
            } else if old.currentID != parent.currentID || old.isPlaying != parent.isPlaying {
                let marked = IndexSet(rows.indices.filter { rows[$0].id == old.currentID || rows[$0].id == parent.currentID })
                if !marked.isEmpty { table.reloadData(forRowIndexes: marked, columnIndexes: [1]) }
            }
        }
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard rows.indices.contains(row), let column = tableColumn?.identifier.rawValue else { return nil }
            let value = rows[row]
            if column == "title" {
                let host = PlaylistTitleHost(rootView: PlaylistTitleCell(row: value, current: value.id == parent.currentID, playing: parent.isPlaying))
                host.toolTip = value.sourceName
                return host
            }
            let title = column == "number" ? "\(row + 1)" : column == "artist" ? value.metadata.displayArtist : value.metadata.displayAlbum
            let field = NSTextField(labelWithString: title)
            field.lineBreakMode = .byTruncatingTail
            field.textColor = .secondaryLabelColor
            field.font = .systemFont(ofSize: column == "number" ? 11 : 13)
            let cell = NSTableCellView()
            cell.textField = field
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            if column == "number" { field.alignment = .right }
            return cell
        }
        private var selected: Set<String> {
            Set(table?.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil } ?? [])
        }
        @objc func playClicked() {
            guard let row = table?.clickedRow, rows.indices.contains(row), rows[row].state.canPlay else { return }
            parent.play(rows[row].id)
        }
        func playSelected() {
            guard let row = table?.selectedRow, rows.indices.contains(row), rows[row].state.canPlay else { return }
            parent.play(rows[row].id)
        }
        func removeSelected() {
            guard !parent.model.isWorking, !selected.isEmpty else { return }
            parent.model.remove(selected, from: parent.playlist)
        }
        func menu(_ row: Int) -> NSMenu? {
            guard let table, rows.indices.contains(row) else { return nil }
            if !table.selectedRowIndexes.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
            let ids = selected, playlist = parent.playlist
            let menu = NSMenu(); menu.autoenablesItems = false
            let playable = rows.filter { ids.contains($0.id) && $0.state.canPlay }
            if let first = playable.first { menu.addItem(item("播放", enabled: !parent.model.isWorking) { [weak self] in self?.parent.play(first.id) }) }
            menu.addItem(item("加入队列", enabled: !playable.isEmpty) { [weak self] in self?.parent.enqueue(ids) })
            menu.addItem(.separator())
            menu.addItem(item("从播放列表移除", enabled: !parent.model.isWorking) { [weak self] in self?.parent.model.remove(ids, from: playlist) })
            return menu
        }
        private func item(_ title: String, enabled: Bool, action: @escaping () -> Void) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(runItem(_:)), keyEquivalent: "")
            item.target = self; item.isEnabled = enabled; item.representedObject = PlaylistMenuAction(action)
            return item
        }
        @objc private func runItem(_ item: NSMenuItem) { (item.representedObject as? PlaylistMenuAction)?.action() }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard rows.indices.contains(row), !parent.model.isWorking else { return nil }
            let moving = selected.contains(rows[row].id) ? selected : [rows[row].id]
            let drag = PlaylistOrderDrag(playlistID: parent.playlist.id, revision: parent.playlist.revision, order: rows.map(\.id), moving: moving)
            do {
                let item = NSPasteboardItem()
                item.setData(try JSONEncoder().encode(drag), forType: PlaylistOrderDrag.type)
                return item
            } catch { AppLog.persistence.error("Playlist reorder drag could not be encoded"); return nil }
        }
        private func order(_ info: any NSDraggingInfo, to row: Int) -> [String]? {
            guard let items = info.draggingPasteboard.pasteboardItems, !items.isEmpty else { return nil }
            var moving: Set<String> = []
            for item in items {
                guard let data = item.data(forType: PlaylistOrderDrag.type), let drag = try? JSONDecoder().decode(PlaylistOrderDrag.self, from: data),
                      drag.playlistID == parent.playlist.id, drag.revision == parent.playlist.revision,
                      drag.order == parent.playlist.items.map(\.id) else { return nil }
                moving.formUnion(drag.moving)
            }
            return parent.playlist.moving(moving, to: row)
        }
        private func additions(_ info: any NSDraggingInfo) -> [PlaylistItem]? {
            guard let items = info.draggingPasteboard.pasteboardItems, !items.isEmpty else { return nil }
            let data = items.compactMap { $0.data(forType: .init(LibraryQueueDrag.typeIdentifier)) }
            guard data.count == items.count, let tracks = PlaylistLibraryDrop.tracks(data, in: parent.library) else { return nil }
            let existing = Set(parent.playlist.items.map(\.id))
            let result = tracks.filter { !existing.contains($0.id) }.map { PlaylistItem.capture($0, in: parent.library) }
            return result.isEmpty ? nil : result
        }
        func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
            guard info.draggingSource != nil, !parent.model.isWorking, (0...rows.count).contains(row) else { return [] }
            let result: NSDragOperation
            if order(info, to: row) != nil { result = .move }
            else if additions(info) != nil { result = .copy }
            else { return [] }
            tableView.setDropRow(row, dropOperation: .above)
            return result
        }
        func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation operation: NSTableView.DropOperation) -> Bool {
            guard info.draggingSource != nil, !parent.model.isWorking, (0...rows.count).contains(row) else { return false }
            if let order = order(info, to: row) { parent.model.reorder(order, in: parent.playlist); return true }
            if let additions = additions(info) { parent.model.insert(additions, into: parent.playlist, at: row); return true }
            return false
        }
    }
}

@MainActor
private final class PlaylistMenuAction {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
}
@MainActor
private final class PlaylistNativeTable: NSTableView {
    var makeMenu: ((Int) -> NSMenu?)?
    var activate: (() -> Void)?
    var remove: (() -> Void)?
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?(row(at: convert(event.locationInWindow, from: nil))) }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { activate?() }
        else if [51,117].contains(event.keyCode), event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty { remove?() }
        else { super.keyDown(with: event) }
    }
}
@MainActor
private final class PlaylistTitleHost: NSHostingView<PlaylistTitleCell> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
private struct PlaylistTitleCell: View {
    let row: PlaylistRow
    let current: Bool
    let playing: Bool
    var body: some View {
        HStack(spacing: 8) {
            AlbumArtwork(data: row.metadata.artwork, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.metadata.displayTitle(for: row.item.track)).lineLimit(1)
                if let status = row.state.title { Text(status).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 4)
            if current { Image(systemName: playing ? "speaker.wave.2.fill" : "pause.fill").foregroundStyle(Color.accentColor).accessibilityLabel("当前歌曲") }
        }.foregroundStyle(row.state.canPlay ? .primary : .secondary)
        .padding(.horizontal, 5).frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
