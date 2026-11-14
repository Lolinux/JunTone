import AppKit


/// One fixed-size card for a batch, independent of the number of selected rows.
@MainActor
enum BatchDragPreview {
    static func apply(to session: NSDraggingSession, in table: NSTableView, screenPoint: NSPoint, count: Int) {
        guard count > 1, let window = table.window else { return }
        // Keep the card at the pointer even if the first selected row is offscreen.
        let point = table.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        let preview = image(count: count)
        let frame = NSRect(origin: NSPoint(x: point.x + 12, y: point.y + 12), size: preview.size)
        session.draggingFormation = .none
        session.enumerateDraggingItems(options: [], for: table, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
            item.setDraggingFrame(frame, contents: preview)
        }
    }

    static func image(count: Int) -> NSImage {
        let label = "\(count) 首歌曲"
        return NSImage(size: NSSize(width: 180, height: 40), flipped: false) { rect in
            let card = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
            NSColor.controlBackgroundColor.setFill(); card.fill()
            NSColor.separatorColor.setStroke(); card.stroke()
            let icon = NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)
            icon?.draw(in: NSRect(x: 12, y: 11, width: 18, height: 18))
            (label as NSString).draw(at: NSPoint(x: 40, y: 12), withAttributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor
            ])
            return true
        }
    }
}
