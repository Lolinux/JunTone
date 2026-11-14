import Foundation

/// Collapse a plain click at mouse-up without waiting for AppKit's delayed
/// multi-selection action. Keep the first-click batch available for a genuine
/// double-click, which must still activate the original selected songs.
struct LibraryClickSelection {
    private struct Click {
        let row: Int
        let time: TimeInterval
        let selection: IndexSet
    }
    private var recent: Click?
    private var pending: Click?

    mutating func begin(row: Int, selection: IndexSet, clickCount: Int, timestamp: TimeInterval,
                        doubleClickInterval: TimeInterval, unmodified: Bool) -> IndexSet? {
        pending = nil
        let previous = recent
        recent = nil
        guard unmodified else { return nil }
        if clickCount == 2, let previous, previous.row == row,
           timestamp >= previous.time, timestamp - previous.time <= doubleClickInterval {
            return previous.selection
        }
        guard clickCount == 1, selection.count > 1, selection.contains(row) else { return nil }
        let click = Click(row: row, time: timestamp, selection: selection)
        pending = click; recent = click
        return nil
    }

    mutating func end(releasedRow: Int?) -> IndexSet? {
        defer { pending = nil }
        guard let pending else { return nil }
        guard releasedRow == pending.row else { recent = nil; return nil }
        return IndexSet(integer: pending.row)
    }

    mutating func cancel() { pending = nil; recent = nil }
}
