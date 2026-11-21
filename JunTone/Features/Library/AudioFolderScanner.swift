import Foundation

struct LibraryTrack: Identifiable, Codable, Equatable, Sendable {
    let relativePath: String
    var sourceID: String? = nil
    var cue: CUETrack? = nil
    var id: String { sourceID.map { "\($0)|\(relativePath)" } ?? relativePath }
    var audioPath: String { cue?.audioPath ?? relativePath }
    var reference: Self { Self(relativePath: relativePath, sourceID: sourceID) }
    var title: String { URL(fileURLWithPath: relativePath).deletingPathExtension().lastPathComponent }
}

struct FolderScanResult: Equatable, Sendable {
    let audioCount: Int
    let skippedItemCount: Int
    var tracks: [LibraryTrack] = []
    var fingerprints: [String: LibraryFileFingerprint] = [:]
    var cueSheets: [String: LibraryFileFingerprint] = [:]
}

struct FolderEnumerationUpdate: Equatable, Sendable {
    let found: Int
    let visited: Int
}

typealias FolderEnumerationHandler = @Sendable (FolderEnumerationUpdate) async -> Void

protocol FolderScanning: Sendable {
    func scan(_ url: URL) async throws -> FolderScanResult
    func scan(_ url: URL, progress: FolderEnumerationHandler?) async throws -> FolderScanResult
}

extension FolderScanning {
    func scan(_ url: URL, progress: FolderEnumerationHandler?) async throws -> FolderScanResult {
        try await scan(url)
    }
}

struct AudioFolderScanner: FolderScanning {
    func scan(_ url: URL) async throws -> FolderScanResult {
        try await scan(url, progress: nil)
    }

    func scan(_ url: URL, progress: FolderEnumerationHandler?) async throws -> FolderScanResult {
        let channel = AsyncStream<FolderEnumerationUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observer = Task {
            for await update in channel.stream {
                guard !Task.isCancelled else { return }
                await progress?(update)
            }
        }
        let worker = Task.detached(priority: .userInitiated) {
            defer { channel.continuation.finish() }
            return try Self.countFiles(in: url, report: { channel.continuation.yield($0) })
        }
        return try await withTaskCancellationHandler {
            do {
                let result = try await worker.value
                await observer.value
                try Task.checkCancellation()
                return result
            } catch {
                observer.cancel()
                channel.continuation.finish()
                await observer.value
                throw error
            }
        } onCancel: {
            worker.cancel()
            observer.cancel()
            channel.continuation.finish()
        }
    }

    private static func countFiles(in root: URL, report: @Sendable (FolderEnumerationUpdate) -> Void) throws -> FolderScanResult {
        try Task.checkCancellation()
        report(FolderEnumerationUpdate(found: 0, visited: 0))
        let manager = FileManager.default
        do {
            let values = try root.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true else { throw LibraryFolderError.folderUnavailable }
            // Fail explicitly on an unreadable root instead of reporting an empty music folder.
            _ = try manager.contentsOfDirectory(atPath: root.path)
        } catch {
            throw LibraryFolderError.folderUnavailable
        }

        let keys = LibraryFileFingerprint.keys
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
        var visited = 0
        var lastReport = ContinuousClock.now
        var tracks: [LibraryTrack] = []
        var fingerprints: [String: LibraryFileFingerprint] = [:]
        var cueSheets: [String: LibraryFileFingerprint] = [:]
        for case let file as URL in enumerator {
            try Task.checkCancellation()
            visited += 1
            if lastReport.duration(to: ContinuousClock.now) >= .milliseconds(100) {
                report(FolderEnumerationUpdate(found: count, visited: visited))
                lastReport = ContinuousClock.now
            }
            do {
                let values = try file.resourceValues(forKeys: keys)
                if values.isSymbolicLink == true {
                    // URL enumeration does not descend into symbolic links.
                    continue
                }
                if values.isRegularFile == true && SupportedAudioFormat.candidate(file) != nil {
                    count += 1
                    let relative = file.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
                    tracks.append(LibraryTrack(relativePath: relative))
                    fingerprints[relative] = LibraryFileFingerprint(values)
                } else if file.pathExtension.lowercased() == "cue", let fingerprint = LibraryFileFingerprint(values) {
                    let relative = file.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
                    cueSheets[relative] = fingerprint
                }
            } catch {
                skipped += 1
            }
        }
        try Task.checkCancellation()
        tracks.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        report(FolderEnumerationUpdate(found: count, visited: visited))
        return FolderScanResult(audioCount: count, skippedItemCount: skipped, tracks: tracks, fingerprints: fingerprints, cueSheets: cueSheets)
    }
}
