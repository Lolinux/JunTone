import Foundation

struct LibraryFolderSummary: Equatable, Sendable {
    var name: String
    let scan: FolderScanResult
    var bookmarkData: Data? = nil
    var indexedMetadata: [String: TrackMetadata]? = nil
    var indexRevision: String? = nil
    var restoredFromIndex = false
}

protocol LibraryFolderServing: Sendable {
    func restore() async throws -> LibraryFolderSummary?
    func select(_ url: URL) async throws -> LibraryFolderSummary
    func rescan() async throws -> LibraryFolderSummary?
}

extension LibraryFolderServing {
    func rescan() async throws -> LibraryFolderSummary? { try await restore() }
}

actor LibraryFolderService: LibraryFolderServing {
    private let store: any FolderBookmarkStoring
    private let access: any FolderAccessProviding
    private let scanner: any FolderScanning

    init(
        store: any FolderBookmarkStoring = FolderBookmarkStore(),
        access: any FolderAccessProviding = SecurityScopedFolderAccess(),
        scanner: any FolderScanning = FLACFolderScanner()
    ) {
        self.store = store
        self.access = access
        self.scanner = scanner
    }

    func restore() async throws -> LibraryFolderSummary? {
        let data: Data?
        do { data = try store.load() }
        catch { throw LibraryFolderError.bookmarkUnreadable }
        guard let data else { return nil }

        let resolved: ResolvedFolder
        do { resolved = try access.resolveBookmark(data) }
        catch { throw LibraryFolderError.authorizationInvalid }
        return try await scanAndSave(resolved.url, saveBookmark: resolved.isStale, existingBookmark: data)
    }

    func select(_ url: URL) async throws -> LibraryFolderSummary {
        try await scanAndSave(url, saveBookmark: true)
    }

    private func scanAndSave(_ url: URL, saveBookmark: Bool, existingBookmark: Data? = nil) async throws -> LibraryFolderSummary {
        try Task.checkCancellation()
        guard access.startAccess(to: url) else { throw LibraryFolderError.authorizationInvalid }
        defer { access.stopAccess(to: url) }

        let scan = try await scanner.scan(url)
        try Task.checkCancellation()
        var bookmarkData = existingBookmark
        if saveBookmark {
            let bookmark: Data
            do { bookmark = try access.createBookmark(for: url) }
            catch { throw LibraryFolderError.authorizationInvalid }
            try Task.checkCancellation()
            do { try store.save(bookmark) }
            catch { throw LibraryFolderError.bookmarkSaveFailed }
            bookmarkData = bookmark
        }
        return LibraryFolderSummary(name: url.lastPathComponent, scan: scan, bookmarkData: bookmarkData)
    }
}
