import Foundation

struct LibraryTrack: Identifiable, Equatable, Sendable {
    let relativePath: String
    var id: String { relativePath }
    var title: String { URL(fileURLWithPath: relativePath).deletingPathExtension().lastPathComponent }
}

struct FolderScanResult: Equatable, Sendable {
    let flacCount: Int
    let skippedItemCount: Int
    var tracks: [LibraryTrack] = []
}

protocol FolderScanning: Sendable {
    func scan(_ url: URL) async throws -> FolderScanResult
}

struct FLACFolderScanner: FolderScanning {
    func scan(_ url: URL) async throws -> FolderScanResult {
        let worker = Task.detached(priority: .userInitiated) {
            try Self.countFiles(in: url)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func countFiles(in root: URL) throws -> FolderScanResult {
        try Task.checkCancellation()
        let manager = FileManager.default
        do {
            let values = try root.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true else { throw LibraryFolderError.folderUnavailable }
            // Fail explicitly on an unreadable root instead of reporting an empty music folder.
            _ = try manager.contentsOfDirectory(atPath: root.path)
        } catch {
            throw LibraryFolderError.folderUnavailable
        }

        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        var skipped = 0
        guard let enumerator = manager.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in
                skipped += 1
                return !Task.isCancelled
            }
        ) else { throw LibraryFolderError.folderUnavailable }

        var count = 0
        var tracks: [LibraryTrack] = []
        for case let file as URL in enumerator {
            try Task.checkCancellation()
            do {
                let values = try file.resourceValues(forKeys: keys)
                if values.isSymbolicLink == true {
                    // URL enumeration does not descend into symbolic links.
                    continue
                }
                if values.isRegularFile == true && file.pathExtension.lowercased() == "flac" {
                    count += 1
                    let relative = file.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
                    tracks.append(LibraryTrack(relativePath: relative))
                }
            } catch {
                skipped += 1
            }
        }
        try Task.checkCancellation()
        tracks.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        return FolderScanResult(flacCount: count, skippedItemCount: skipped, tracks: tracks)
    }
}
