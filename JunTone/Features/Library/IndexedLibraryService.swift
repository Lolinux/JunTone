import Foundation

actor IndexedLibraryService: LibraryFolderServing {
    private let index: any LibraryIndexStoring
    private let legacy: any FolderBookmarkStoring
    private let access: any FolderAccessProviding
    private let scanner: any FolderScanning
    private let metadata: any TrackMetadataProviding

    init(index: any LibraryIndexStoring, legacy: any FolderBookmarkStoring = FolderBookmarkStore(), access: any FolderAccessProviding = SecurityScopedFolderAccess(), scanner: any FolderScanning = AudioFolderScanner(), metadata: any TrackMetadataProviding = TrackMetadataService()) {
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
        return try await build(resolved.url, bookmark: resolved.isStale ? nil : bookmark, previous: saved, progress: progress)
    }

    private func build(_ url: URL, bookmark: Data?, previous: LibraryFolderSummary? = nil, progress: LibraryProgressHandler?) async throws -> LibraryFolderSummary {
        let started = ContinuousClock.now
        try acquire(url)
        defer { access.stopAccess(to: url) }
        await progress?(.enumerating)
        let discovery = try await scanner.scan(url, progress: { update in
            await progress?(.discovering(found: update.found, visited: update.visited))
        })
        guard discovery.skippedItemCount == 0 else { throw LibraryIndexError.incompleteScan }
        let scan = try CUESheet.expand(discovery, root: url, previous: previous?.scan)
        let bookmarkData: Data
        do { bookmarkData = try bookmark ?? access.createBookmark(for: url) }
        catch { throw LibraryFolderError.authorizationInvalid }
        let tracks = scan.tracks
        var reused: [String: TrackMetadata] = [:]
        var pending: [LibraryTrack] = []
        let oldTracks = Dictionary(uniqueKeysWithValues: (previous?.scan.tracks ?? []).map { ($0.id, $0) })
        for track in tracks {
            try Task.checkCancellation()
            if let fingerprint = scan.fingerprints[track.id], fingerprint == previous?.scan.fingerprints[track.id],
               let value = previous?.indexedMetadata?[track.id], !value.hasReadWarning,
               previous?.pendingAlbumTags.contains(track.id) == false, oldTracks[track.id]?.cue == track.cue {
                reused[track.id] = value
            } else { pending.append(track) }
        }
        let oldPaths = Set(oldTracks.keys)
        let newPaths = Set(tracks.map(\.id))
        let added = newPaths.subtracting(oldPaths).count
        let report = LibraryScanReport(added: added, refreshed: pending.count - added, removed: oldPaths.subtracting(newPaths).count, reused: reused.count)
        if let previous, pending.isEmpty, report.removed == 0, scan == previous.scan,
           bookmarkData == previous.bookmarkData, url.lastPathComponent == previous.name {
            try verifyCUESheets(discovery.cueSheets, root: url)
            try Task.checkCancellation()
            var result = previous
            result.restoredFromIndex = false
            result.scanReport = report
            log(report, started: started)
            return result
        }
        if !pending.isEmpty { await metadata.invalidateCache() }
        let values = try await readPending(pending, root: url, fingerprints: scan.fingerprints, bookmark: bookmarkData, progress: progress)
        try Task.checkCancellation()
        try verifyCUESheets(discovery.cueSheets, root: url)
        await progress?(.saving)
        let summary = LibraryFolderSummary(name: url.lastPathComponent, scan: scan, bookmarkData: bookmarkData, indexedMetadata: reused.merging(values) { _, fresh in fresh })
        var saved: LibraryFolderSummary
        if let revision = previous?.indexRevision {
            saved = try await index.update(summary, reusing: Set(reused.keys), expectedRevision: revision)
        } else { saved = try await index.replace(summary) }
        saved.scanReport = report
        log(report, started: started)
        return saved
    }

    private func verifyCUESheets(_ sheets: [String: LibraryFileFingerprint], root: URL) throws {
        for (path, fingerprint) in sheets {
            try Task.checkCancellation()
            guard (try? LibraryFileFingerprint.read(root.appending(path: path))) == fingerprint else {
                throw LibraryIndexError.fileChangedDuringScan
            }
        }
    }

    private func readPending(_ tracks: [LibraryTrack], root: URL, fingerprints: [String: LibraryFileFingerprint], bookmark: Data, progress: LibraryProgressHandler?) async throws -> [String: TrackMetadata] {
        guard !tracks.isEmpty else { return [:] }
        let provider = metadata
        // A single physical FLAC can contribute many virtual rows.
        let files = Array(Dictionary(grouping: tracks, by: \.audioPath).values)
        await progress?(.metadata(completed: 0, total: tracks.count))
        return try await withThrowingTaskGroup(of: [(String, TrackMetadata)].self) { group in
            var next = 0
            var values: [String: TrackMetadata] = [:]
            var lastReport = ContinuousClock.now
            for groupTracks in files.prefix(4) {
                group.addTask { try await Self.read(groupTracks, root: root, fingerprints: fingerprints, bookmark: bookmark, provider: provider) }
                next += 1
            }
            while let results = try await group.next() {
                try Task.checkCancellation()
                for (path, value) in results { values[path] = value }
                if lastReport.duration(to: ContinuousClock.now) >= .milliseconds(100) || values.count == tracks.count {
                    await progress?(.metadata(completed: values.count, total: tracks.count))
                    lastReport = ContinuousClock.now
                }
                if next < files.count {
                    let groupTracks = files[next]
                    group.addTask { try await Self.read(groupTracks, root: root, fingerprints: fingerprints, bookmark: bookmark, provider: provider) }
                    next += 1
                }
            }
            return values
        }
    }

    nonisolated private static func read(_ tracks: [LibraryTrack], root: URL, fingerprints: [String: LibraryFileFingerprint], bookmark: Data, provider: any TrackMetadataProviding) async throws -> [(String, TrackMetadata)] {
        try Task.checkCancellation()
        guard let track = tracks.first else { return [] }
        let file = LibraryTrack(relativePath: track.audioPath, sourceID: track.sourceID)
        let value: TrackMetadata
        do { value = try await provider.metadata(for: file, bookmark: bookmark) }
        catch {
            if error is CancellationError { throw error }
            AppLog.metadata.warning("Index uses fallback for an unreadable track")
            value = TrackMetadata(hasReadWarning: true)
        }
        try Task.checkCancellation()
        if let fingerprint = fingerprints[track.id] {
            let after: LibraryFileFingerprint?
            do { after = try LibraryFileFingerprint.read(root.appending(path: track.audioPath)) }
            catch { throw LibraryIndexError.fileChangedDuringScan }
            guard fingerprint == after else { throw LibraryIndexError.fileChangedDuringScan }
        }
        return tracks.map { ($0.id, $0.cue?.metadata(from: value) ?? value) }
    }

    private func log(_ report: LibraryScanReport, started: ContinuousClock.Instant) {
        let elapsed = started.duration(to: ContinuousClock.now)
        AppLog.library.info("Library scan completed: added=\(report.added) refreshed=\(report.refreshed) removed=\(report.removed) reused=\(report.reused) metadataReads=\(report.readCount) elapsed=\(String(describing: elapsed), privacy: .public)")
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
