import Foundation

actor IndexedLibraryService: LibraryFolderServing {
    private let index: any LibraryIndexStoring
    private let legacy: any FolderBookmarkStoring
    private let access: any FolderAccessProviding
    private let scanner: any FolderScanning
    private let metadata: any TrackMetadataProviding

    init(index: any LibraryIndexStoring, legacy: any FolderBookmarkStoring = FolderBookmarkStore(), access: any FolderAccessProviding = SecurityScopedFolderAccess(), scanner: any FolderScanning = FLACFolderScanner(), metadata: any TrackMetadataProviding = TrackMetadataService()) {
        self.index = index
        self.legacy = legacy
        self.access = access
        self.scanner = scanner
        self.metadata = metadata
    }

    func restore() async throws -> LibraryFolderSummary? {
        if var saved = try await index.load() {
            guard let bookmark = saved.bookmarkData else { throw LibraryIndexError.invalidRecord }
            let resolved = try resolve(bookmark)
            try acquire(resolved.url)
            defer { access.stopAccess(to: resolved.url) }
            try verifyDirectory(resolved.url)
            if resolved.isStale || saved.name != resolved.url.lastPathComponent {
                do { saved.bookmarkData = try access.createBookmark(for: resolved.url) }
                catch { throw LibraryFolderError.authorizationInvalid }
                saved.name = resolved.url.lastPathComponent
                try Task.checkCancellation()
                saved = try await index.replace(saved)
            }
            saved.restoredFromIndex = true
            return saved
        }
        let bookmark: Data?
        do { bookmark = try legacy.load() }
        catch { throw LibraryFolderError.bookmarkUnreadable }
        guard let bookmark else { return nil }
        let resolved = try resolve(bookmark)
        return try await build(resolved.url, bookmark: resolved.isStale ? nil : bookmark)
    }

    func select(_ url: URL) async throws -> LibraryFolderSummary { try await build(url, bookmark: nil) }

    func rescan() async throws -> LibraryFolderSummary? {
        guard let saved = try await index.load(), let bookmark = saved.bookmarkData else { return try await restore() }
        let resolved = try resolve(bookmark)
        return try await build(resolved.url, bookmark: resolved.isStale ? nil : bookmark)
    }

    private func build(_ url: URL, bookmark: Data?) async throws -> LibraryFolderSummary {
        try acquire(url)
        defer { access.stopAccess(to: url) }
        let scan = try await scanner.scan(url)
        guard scan.skippedItemCount == 0 else { throw LibraryIndexError.incompleteScan }
        let bookmarkData: Data
        do { bookmarkData = try bookmark ?? access.createBookmark(for: url) }
        catch { throw LibraryFolderError.authorizationInvalid }
        await metadata.invalidateCache()
        var values: [String: TrackMetadata] = [:]
        for track in scan.tracks {
            try Task.checkCancellation()
            do {
                values[track.id] = try await metadata.metadata(for: track, bookmark: bookmarkData)
            } catch {
                if error is CancellationError { throw error }
                values[track.id] = TrackMetadata(hasReadWarning: true)
                AppLog.metadata.warning("Index uses fallback for an unreadable track")
            }
        }
        try Task.checkCancellation()
        return try await index.replace(LibraryFolderSummary(name: url.lastPathComponent, scan: scan, bookmarkData: bookmarkData, indexedMetadata: values))
    }

    private func resolve(_ bookmark: Data) throws -> ResolvedFolder {
        try Task.checkCancellation()
        do { return try access.resolveBookmark(bookmark) }
        catch { throw LibraryFolderError.authorizationInvalid }
    }
    private func acquire(_ url: URL) throws {
        try Task.checkCancellation()
        guard access.startAccess(to: url) else { throw LibraryFolderError.authorizationInvalid }
    }
    private func verifyDirectory(_ url: URL) throws {
        do {
            guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
                  FileManager.default.isReadableFile(atPath: url.path) else { throw LibraryFolderError.folderUnavailable }
        } catch { throw LibraryFolderError.folderUnavailable }
    }
}
