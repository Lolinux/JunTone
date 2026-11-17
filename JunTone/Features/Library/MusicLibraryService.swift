import Foundation

protocol MountedVolumesProviding: Sendable { func contains(_ id: String) -> Bool }
struct MountedVolumes: MountedVolumesProviding {
    func contains(_ id: String) -> Bool {
        let ids = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeUUIDStringKey]) ?? [])
            .compactMap { try? $0.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString }
        return ids.isEmpty || ids.contains(id)
    }
}

enum MusicLibraryError: LocalizedError {
    case alreadyAdded, overlapping, missingSource
    var errorDescription: String? {
        switch self {
        case .alreadyAdded: "这个文件夹已添加。"
        case .overlapping: "这个位置与已有音乐文件夹重叠。请只保留上层或下层文件夹，避免重复收录。"
        case .missingSource: "这个音乐文件夹已被移除。"
        }
    }
}

actor MusicLibraryService: MusicLibraryServing {
    private let index: SQLiteLibraryIndex
    private let access: any FolderAccessProviding
    private let scanner: any FolderScanning
    private let metadata: any TrackMetadataProviding
    private let legacy: any FolderBookmarkStoring
    private let volumes: any MountedVolumesProviding

    init(index: SQLiteLibraryIndex, access: any FolderAccessProviding = SecurityScopedFolderAccess(), scanner: any FolderScanning = AudioFolderScanner(), metadata: any TrackMetadataProviding = TrackMetadataService(), legacy: any FolderBookmarkStoring = FolderBookmarkStore(), volumes: any MountedVolumesProviding = MountedVolumes()) {
        self.index = index; self.access = access; self.scanner = scanner
        self.metadata = metadata; self.legacy = legacy; self.volumes = volumes
    }

    func snapshot() async throws -> MusicLibrarySnapshot { try await index.librarySnapshot() }

    func perform(_ action: MusicLibraryAction, progress: LibraryProgressHandler?, changed: (@Sendable (MusicLibrarySnapshot) async -> Void)?) async throws -> MusicLibraryResult {
        var reports: [LibraryScanReport] = []
        var issues: [String] = []
        var unavailable = false
        switch action {
        case .restore:
            if try await index.needsLegacyImport() {
                if try await snapshot().folders.isEmpty {
                    _ = try await folderService(id: "primary").restore(progress: progress)
                }
                try await index.markLegacyImported()
            }
            await changed?(try await snapshot())
            try await checkAll()
        case .checkAvailability:
            try await checkAll()
        case .remove(let id):
            try await index.removeFolder(id)
        case .setExcluded(let tracks, let excluded):
            try await index.setExcluded(tracks, excluded: excluded)
        case .add(let urls):
            try await checkAll()
            // Parent locations first makes a batch's overlap handling predictable.
            for url in urls.sorted(by: { $0.pathComponents.count < $1.pathComponents.count }) {
                try Task.checkCancellation()
                await progress?(.folder(url.lastPathComponent))
                do {
                    let location = try inspect(url)
                    try await validate(location.path, excluding: nil)
                    let id = UUID().uuidString
                    let saved = try await folderService(id: id, location: location.path, volumeID: location.volumeID).select(url, progress: progress)
                    if let report = saved.scanReport { reports.append(report) }
                    try await index.markLegacyImported()
                    await changed?(try await snapshot())
                } catch {
                    if error is CancellationError { throw error }
                    issues.append("\(url.lastPathComponent)：\(error.localizedDescription)")
                    AppLog.library.error("Adding a music folder failed")
                }
            }
        case .reauthorize(let id, let url):
            guard try await snapshot().folders.contains(where: { $0.id == id }) else { throw MusicLibraryError.missingSource }
            let location = try inspect(url)
            try await validate(location.path, excluding: id)
            await progress?(.folder(url.lastPathComponent))
            let saved = try await folderService(id: id, location: location.path, volumeID: location.volumeID).select(url, progress: progress)
            if let report = saved.scanReport { reports.append(report) }
        case .update(let requestedID):
            try await checkAll()
            let folders = try await snapshot().folders.filter { requestedID == nil || $0.id == requestedID }
            for folder in folders {
                try Task.checkCancellation()
                guard folder.state.canPlay else { unavailable = true; continue }
                await progress?(.folder(folder.name))
                do {
                    let saved = try await folderService(id: folder.id, location: folder.location, volumeID: folder.volumeID).rescan(progress: progress)
                    if let report = saved?.scanReport { reports.append(report) }
                } catch {
                    if error is CancellationError { throw error }
                    _ = try await check(folder)
                    if let current = try await snapshot().folders.first(where: { $0.id == folder.id }), current.state.canPlay {
                        try await index.setFolderDetails(folder.id, state: .updateFailed)
                        issues.append("\(folder.name)：\(error.localizedDescription)")
                    } else { unavailable = true }
                    AppLog.library.error("Updating a music folder failed; saved tracks retained")
                }
                await changed?(try await snapshot())
            }
        }
        let total = reports.isEmpty ? nil : LibraryScanReport(
            added: reports.reduce(0) { $0 + $1.added }, refreshed: reports.reduce(0) { $0 + $1.refreshed },
            removed: reports.reduce(0) { $0 + $1.removed }, reused: reports.reduce(0) { $0 + $1.reused })
        return MusicLibraryResult(snapshot: try await snapshot(), issues: issues, report: total, skippedUnavailable: unavailable)
    }

    private func folderService(id: String, location: String = "", volumeID: String? = nil) -> IndexedLibraryService {
        IndexedLibraryService(index: SQLiteLibraryIndex(fileURL: index.fileURL, sourceID: id, location: location, volumeID: volumeID), legacy: legacy, access: access, scanner: scanner, metadata: metadata)
    }

    private func checkAll() async throws {
        for folder in try await snapshot().folders {
            try Task.checkCancellation()
            _ = try await check(folder)
        }
    }

    @discardableResult
    private func check(_ folder: MusicFolder) async throws -> MusicFolderState {
        if let volume = folder.volumeID, !volumes.contains(volume) {
            try await index.setFolderDetails(folder.id, state: .offline)
            return .offline
        }
        let resolved: ResolvedFolder
        do { resolved = try access.resolveBookmark(folder.bookmark) }
        catch {
            let state: MusicFolderState = isMissing(error) ? .offline : .needsAuthorization
            try await index.setFolderDetails(folder.id, state: state)
            return state
        }
        guard access.startAccess(to: resolved.url) else {
            try await index.setFolderDetails(folder.id, state: .needsAuthorization, location: resolved.url.standardizedFileURL.path)
            return .needsAuthorization
        }
        defer { access.stopAccess(to: resolved.url) }
        let values: URLResourceValues
        do {
            values = try resolved.url.resourceValues(forKeys: [.isDirectoryKey, .volumeUUIDStringKey])
            guard values.isDirectory == true else { throw LibraryFolderError.folderUnavailable }
            _ = try FileManager.default.contentsOfDirectory(atPath: resolved.url.path)
        } catch {
            if error is CancellationError { throw error }
            let state: MusicFolderState = isMissing(error) || error as? LibraryFolderError == .folderUnavailable ? .offline : .needsAuthorization
            try await index.setFolderDetails(folder.id, state: state)
            return state
        }
        if resolved.isStale {
            // Refresh only authorization; cached metadata/fingerprints remain intact.
            _ = try await folderService(id: folder.id).restore()
        }
        let state: MusicFolderState = folder.state == .updateFailed ? .updateFailed : .available
        try await index.setFolderDetails(folder.id, state: state, location: resolved.url.resolvingSymlinksInPath().standardizedFileURL.path, volumeID: values.volumeUUIDString)
        return state
    }

    private func inspect(_ url: URL) throws -> (path: String, volumeID: String?) {
        guard access.startAccess(to: url) else { throw LibraryFolderError.authorizationInvalid }
        defer { access.stopAccess(to: url) }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .volumeUUIDStringKey])
        guard values.isDirectory == true else { throw LibraryFolderError.folderUnavailable }
        return (url.resolvingSymlinksInPath().standardizedFileURL.path, values.volumeUUIDString)
    }

    private func validate(_ path: String, excluding id: String?) async throws {
        let parts = URL(fileURLWithPath: path).pathComponents
        for folder in try await snapshot().folders where folder.id != id && !folder.location.isEmpty {
            let existing = URL(fileURLWithPath: folder.location).pathComponents
            if parts == existing { throw MusicLibraryError.alreadyAdded }
            if parts.starts(with: existing) || existing.starts(with: parts) { throw MusicLibraryError.overlapping }
        }
    }

    private func isMissing(_ error: any Error) -> Bool {
        let value = error as NSError
        if value.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(value.code) { return true }
        if value.domain == NSPOSIXErrorDomain && value.code == 2 { return true }
        if let underlying = value.userInfo[NSUnderlyingErrorKey] as? NSError { return isMissing(underlying) }
        return false
    }
}
