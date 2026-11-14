import Foundation

/// Count completed clicks on the same row, independently of the window's
/// clickCount. A click on A cannot become the first half of a double-click on B.
struct PlaylistClickSequence {
    private var previous: (row: Int, time: TimeInterval, position: CGPoint)?

    mutating func released(row: Int, timestamp: TimeInterval, interval: TimeInterval, position: CGPoint = .zero) -> Bool {
        guard row >= 0 else { cancel(); return false }
        if let previous, previous.row == row, timestamp >= previous.time, timestamp - previous.time <= interval,
           abs(position.x - previous.position.x) <= 6, abs(position.y - previous.position.y) <= 6 {
            self.previous = nil
            return true
        }
        previous = (row, timestamp, position)
        return false
    }

    mutating func cancel() { previous = nil }
}
