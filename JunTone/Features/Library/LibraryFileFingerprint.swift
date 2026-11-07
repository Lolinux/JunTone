import Foundation

/// Attribute comparison avoids opening unchanged audio; it is not a content hash.
struct LibraryFileFingerprint: Equatable, Sendable {
    let size: Int64
    let modified: TimeInterval

    static let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]

    init?(size: Int64, modified: TimeInterval) {
        guard size >= 0, modified.isFinite else { return nil }
        self.size = size
        self.modified = modified
    }

    init?(_ values: URLResourceValues) {
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
        self.init(size: Int64(size), modified: modified.timeIntervalSince1970)
    }

    static func read(_ url: URL) throws -> LibraryFileFingerprint? {
        // Use a fresh URL to avoid cached resource values after an asynchronous read.
        let fresh = URL(fileURLWithPath: url.path)
        return LibraryFileFingerprint(try fresh.resourceValues(forKeys: keys))
    }
}
