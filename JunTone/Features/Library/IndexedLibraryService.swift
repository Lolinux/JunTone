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

    func restore(progress: LibraryProgressHandler? = nil) async throws -> LibraryFolderSummary? {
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
        return try await build(resolved.url, bookmark: resolved.isStale ? nil : bookmark, progress: progress)
    }

    func select(_ url: URL, progress: LibraryProgressHandler? = nil) async throws -> LibraryFolderSummary { try await build(url, bookmark: nil, progress: progress) }

    func rescan(progress: LibraryProgressHandler? = nil) async throws -> LibraryFolderSummary? {
        guard let saved = try await index.load(), let bookmark = saved.bookmarkData else { return try await restore(progress: progress) }
        let resolved = try resolve(bookmark)
        return try await build(resolved.url, bookmark: resolved.isStale ? nil : bookmark, progress: progress)
    }

    private func build(_ url: URL, bookmark: Data?, progress: LibraryProgressHandler?) async throws -> LibraryFolderSummary {
        let started = ContinuousClock.now
        try acquire(url)
        defer { access.stopAccess(to: url) }
        await progress?(.enumerating)
        let scan = try await scanner.scan(url, progress: { update in
            await progress?(.discovering(found: update.found, visited: update.visited))
        })
        guard scan.skippedItemCount == 0 else { throw LibraryIndexError.incompleteScan }
        let bookmarkData: Data
        do { bookmarkData = try bookmark ?? access.createBookmark(for: url) }
        catch { throw LibraryFolderError.authorizationInvalid }
        await metadata.invalidateCache()
        let provider = metadata
        let tracks = scan.tracks
        await progress?(.metadata(completed: 0, total: tracks.count))
        let values = try await withThrowingTaskGroup(of: (String, TrackMetadata).self) { group in
            var next = 0
            var values: [String: TrackMetadata] = [:]
            var lastReport = ContinuousClock.now
            for track in tracks.prefix(4) {
                group.addTask { try await Self.read(track, bookmark: bookmarkData, provider: provider) }
                next += 1
            }
            while let (path, value) = try await group.next() {
                try Task.checkCancellation()
                values[path] = value
                if lastReport.duration(to: ContinuousClock.now) >= .milliseconds(100) || values.count == tracks.count {
                    await progress?(.metadata(completed: values.count, total: tracks.count))
                    lastReport = ContinuousClock.now
                }
                if next < tracks.count {
                    let track = tracks[next]
                    group.addTask { try await Self.read(track, bookmark: bookmarkData, provider: provider) }
                    next += 1
                }
            }
            return values
        }
        try Task.checkCancellation()
        await progress?(.saving)
        let saved = try await index.replace(LibraryFolderSummary(name: url.lastPathComponent, scan: scan, bookmarkData: bookmarkData, indexedMetadata: values))
        let elapsed = started.duration(to: ContinuousClock.now)
        AppLog.library.info("Library scan and save completed: count=\(tracks.count) elapsed=\(String(describing: elapsed), privacy: .public)")
        return saved
    }

    nonisolated private static func read(_ track: LibraryTrack, bookmark: Data, provider: any TrackMetadataProviding) async throws -> (String, TrackMetadata) {
        try Task.checkCancellation()
        do { return (track.id, try await provider.metadata(for: track, bookmark: bookmark)) }
        catch {
            if error is CancellationError { throw error }
            AppLog.metadata.warning("Index uses fallback for an unreadable track")
            return (track.id, TrackMetadata(hasReadWarning: true))
        }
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
