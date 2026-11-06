import Foundation

protocol TrackMetadataProviding: Sendable {
    func metadata(for track: LibraryTrack, bookmark: Data) async throws -> TrackMetadata
    func invalidateCache() async
}

extension TrackMetadataProviding { func invalidateCache() async {} }

actor TrackMetadataService: TrackMetadataProviding {
    func invalidateCache() { cache = [:]; bytes = 0 }
    private struct Key: Hashable {
        let bookmark: Data
        let path: String
        let size: Int?
        let modified: Date?
    }
    private struct Entry {
        let value: TrackMetadata
        var accessed: UInt64
    }

    private let files: any PlaybackFileProviding
    private let reader: any TrackMetadataReading
    private let maximumEntries: Int
    private let maximumBytes: Int
    private var cache: [Key: Entry] = [:]
    private var bytes = 0
    private var clock: UInt64 = 0

    init(files: any PlaybackFileProviding = PlaybackFileAccess(), reader: any TrackMetadataReading = NativeTrackMetadataReader(), maximumEntries: Int = 128, maximumBytes: Int = 16 * 1024 * 1024) {
        self.files = files
        self.reader = reader
        self.maximumEntries = max(1, maximumEntries)
        self.maximumBytes = max(1, maximumBytes)
    }

    func metadata(for track: LibraryTrack, bookmark: Data) async throws -> TrackMetadata {
        try Task.checkCancellation()
        let file = try await files.open(track, bookmark: bookmark)
        defer { withExtendedLifetime(file) {} }
        let attributes = try file.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let key = Key(bookmark: bookmark, path: track.relativePath, size: attributes.fileSize, modified: attributes.contentModificationDate)
        clock &+= 1
        if var entry = cache[key] {
            entry.accessed = clock
            cache[key] = entry
            return entry.value
        }
        let value = try await reader.read(file)
        try Task.checkCancellation()
        let after = try file.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard after.fileSize == attributes.fileSize, after.contentModificationDate == attributes.contentModificationDate,
              value.byteCost <= maximumBytes else { return value }
        if let previous = cache.removeValue(forKey: key) { bytes -= previous.value.byteCost }
        clock &+= 1
        cache[key] = Entry(value: value, accessed: clock)
        bytes += value.byteCost
        while cache.count > maximumEntries || bytes > maximumBytes {
            guard let oldest = cache.min(by: { $0.value.accessed < $1.value.accessed }) else { break }
            bytes -= oldest.value.value.byteCost
            cache.removeValue(forKey: oldest.key)
        }
        return value
    }
}
