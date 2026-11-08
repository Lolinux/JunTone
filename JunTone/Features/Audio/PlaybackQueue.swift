import Foundation

/// An in-memory playback order. Library sorting cannot change it; explicit moves can.
struct PlaybackQueue: Equatable, Sendable {
    private(set) var tracks: [LibraryTrack] = []
    private(set) var index: Int?
    private(set) var mode: PlaybackMode
    private var bag: [Int] = []
    private var history: [Int] = []
    private var historyIndex = 0
    private var isInitialShuffleRound = true

    init(mode: PlaybackMode = .sequential) { self.mode = mode }

    var current: LibraryTrack? { index.map { tracks[$0] } }
    var hasPrevious: Bool {
        guard let index else { return false }
        switch mode {
        case .shuffle: return historyIndex > 0
        case .repeatAll: return true
        case .sequential, .repeatOne: return index > 0
        }
    }
    var hasNext: Bool {
        guard let index else { return false }
        switch mode {
        case .shuffle, .repeatAll: return true
        case .sequential, .repeatOne: return index + 1 < tracks.count
        }
    }

    mutating func setMode(_ mode: PlaybackMode) {
        guard self.mode != mode else { return }
        self.mode = mode
        resetShuffle()
    }

    mutating func start(_ track: LibraryTrack, in tracks: [LibraryTrack]) -> Bool {
        guard let index = tracks.firstIndex(of: track) else { return false }
        self.tracks = tracks
        self.index = index
        resetShuffle()
        return true
    }

    /// The destination is an insertion offset in the original array, as in onMove.
    /// Remapping indices retains the current song, shuffle bag and access history.
    @discardableResult
    mutating func move(fromOffsets offsets: IndexSet, toOffset destination: Int) -> Bool {
        guard !offsets.isEmpty, destination >= 0, destination <= tracks.count,
              offsets.allSatisfy({ tracks.indices.contains($0) }) else { return false }
        let moving = Array(offsets)
        var order = tracks.indices.filter { !offsets.contains($0) }
        let insertion = destination - moving.filter { $0 < destination }.count
        order.insert(contentsOf: moving, at: insertion)
        guard order != Array(tracks.indices) else { return false }
        let newIndex = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        tracks = order.map { tracks[$0] }
        index = index.flatMap { newIndex[$0] }
        bag = bag.compactMap { newIndex[$0] }
        history = history.compactMap { newIndex[$0] }
        return true
    }

    mutating func select(_ track: LibraryTrack) -> Bool {
        guard let index = tracks.firstIndex(of: track) else { return false }
        self.index = index
        resetShuffle()
        return true
    }

    /// Unique library identities; inserting never chooses or starts a song.
    @discardableResult
    mutating func insert(_ candidates: [LibraryTrack], at destination: Int) -> Int {
        guard (0...tracks.count).contains(destination) else { return 0 }
        var seen = Set(tracks.map(\.id))
        let added = candidates.filter { seen.insert($0.id).inserted }
        guard !added.isEmpty else { return 0 }
        let count = added.count
        index = index.map { $0 >= destination ? $0 + count : $0 }
        bag = bag.map { $0 >= destination ? $0 + count : $0 }
        history = history.map { $0 >= destination ? $0 + count : $0 }
        tracks.insert(contentsOf: added, at: destination)
        if !isInitialShuffleRound {
            bag.append(contentsOf: destination..<(destination + count))
            bag.shuffle()
        }
        return count
    }

    /// Removing the current identity leaves the retained queue unselected.
    @discardableResult
    mutating func remove(_ ids: Set<String>) -> Int {
        let retained = tracks.indices.filter { !ids.contains(tracks[$0].id) }
        let count = tracks.count - retained.count
        guard count > 0 else { return 0 }
        let mapping = Dictionary(uniqueKeysWithValues: retained.enumerated().map { ($0.element, $0.offset) })
        index = index.flatMap { mapping[$0] }
        tracks = retained.map { tracks[$0] }
        if index == nil { resetShuffle() }
        else {
            bag = bag.compactMap { mapping[$0] }
            let keptPrefix = history.prefix(historyIndex + 1).filter { mapping[$0] != nil }.count
            history = history.compactMap { mapping[$0] }
            historyIndex = max(0, keptPrefix - 1)
        }
        return count
    }

    @discardableResult
    mutating func next() -> Bool {
        var generator = SystemRandomNumberGenerator()
        return next(using: &generator)
    }

    @discardableResult
    mutating func next<R: RandomNumberGenerator>(using generator: inout R) -> Bool {
        guard hasNext, let index else { return false }
        if mode == .shuffle { return shuffledNext(using: &generator) }
        self.index = mode == .repeatAll ? (index + 1) % tracks.count : index + 1
        return true
    }

    @discardableResult
    mutating func previous() -> Bool {
        guard hasPrevious, let index else { return false }
        if mode == .shuffle {
            historyIndex -= 1
            self.index = history[historyIndex]
        } else {
            self.index = mode == .repeatAll ? (index + tracks.count - 1) % tracks.count : index - 1
        }
        return true
    }

    /// Repeat-one affects natural completion, never the manual next/previous commands.
    mutating func advanceAfterCompletion() -> Bool {
        if mode == .repeatOne { return index != nil }
        return next()
    }

    private mutating func resetShuffle() {
        bag = []
        history = index.map { [$0] } ?? []
        historyIndex = 0
        isInitialShuffleRound = true
    }

    private mutating func shuffledNext<R: RandomNumberGenerator>(using generator: inout R) -> Bool {
        guard let index else { return false }
        if tracks.count == 1 { return true }
        if historyIndex + 1 < history.count {
            historyIndex += 1
            self.index = history[historyIndex]
            return true
        }
        if bag.isEmpty {
            bag = Array(tracks.indices)
            if isInitialShuffleRound { bag.removeAll { $0 == index }; isInitialShuffleRound = false }
            bag.shuffle(using: &generator)
            // A fresh round contains every track, but cannot immediately repeat the last one.
            if bag.last == index, bag.count > 1 { bag.swapAt(0, bag.count - 1) }
        }
        guard let chosen = bag.popLast() else { return false }
        self.index = chosen
        history.append(chosen)
        if history.count > 1024 { history.removeFirst(history.count - 1024) }
        historyIndex = history.count - 1
        return true
    }
}
