/// An in-memory snapshot of library order. Search and rescans cannot reorder it.
struct PlaybackQueue: Equatable, Sendable {
    private(set) var tracks: [LibraryTrack] = []
    private(set) var index: Int?

    var current: LibraryTrack? { index.map { tracks[$0] } }
    var hasPrevious: Bool { index.map { $0 > 0 } ?? false }
    var hasNext: Bool { index.map { $0 + 1 < tracks.count } ?? false }

    mutating func start(_ track: LibraryTrack, in tracks: [LibraryTrack]) -> Bool {
        guard let index = tracks.firstIndex(of: track) else { return false }
        self.tracks = tracks
        self.index = index
        return true
    }

    @discardableResult
    mutating func next() -> Bool {
        guard hasNext, let index else { return false }
        self.index = index + 1
        return true
    }

    @discardableResult
    mutating func previous() -> Bool {
        guard hasPrevious, let index else { return false }
        self.index = index - 1
        return true
    }
}
