import Foundation

struct LibraryFolderSummary: Equatable, Sendable {
    var name: String
    let scan: FolderScanResult
    var bookmarkData: Data? = nil
    var indexedMetadata: [String: TrackMetadata]? = nil
    var indexRevision: String? = nil
    var restoredFromIndex = false
    var scanReport: LibraryScanReport? = nil
    var pendingAlbumTags: Set<String> = []
}

struct LibraryScanReport: Equatable, Sendable {
    let added: Int
    let refreshed: Int
    let removed: Int
    let reused: Int
    var readCount: Int { added + refreshed }
    var isUnchanged: Bool { readCount == 0 && removed == 0 }
    var caption: String {
        var parts: [String] = []
        if added > 0 { parts.append("新增 \(added) 首") }
        if refreshed > 0 { parts.append("更新 \(refreshed) 首") }
        if removed > 0 { parts.append("移除 \(removed) 首") }
        return parts.joined(separator: " · ")
    }
}

enum LibraryScanProgress: Equatable, Sendable {
    case restoring
    case folder(String)
    case enumerating
    case discovering(found: Int, visited: Int)
    case metadata(completed: Int, total: Int)
    case saving

    var caption: String {
        switch self {
        case .folder(let name): "正在检查“\(name)”…"
        case .restoring: "正在读取已保存的曲库…"
        case .enumerating: "正在查找音乐文件…"
        case .discovering(let found, let visited): "已检查 \(visited) 个项目，发现 \(found) 首歌曲"
        case .metadata(let completed, let total): "读取歌曲信息 \(completed) / \(total)"
        case .saving: "正在保存曲库…"
        }
    }
}

typealias LibraryProgressHandler = @Sendable (LibraryScanProgress) async -> Void

protocol LibraryFolderServing: Sendable {
    func restore(progress: LibraryProgressHandler?) async throws -> LibraryFolderSummary?
    func select(_ url: URL, progress: LibraryProgressHandler?) async throws -> LibraryFolderSummary
    func rescan(progress: LibraryProgressHandler?) async throws -> LibraryFolderSummary?
}

extension LibraryFolderServing {
    func restore() async throws -> LibraryFolderSummary? { try await restore(progress: nil) }
    func select(_ url: URL) async throws -> LibraryFolderSummary { try await select(url, progress: nil) }
    func rescan() async throws -> LibraryFolderSummary? { try await rescan(progress: nil) }
    func rescan(progress: LibraryProgressHandler?) async throws -> LibraryFolderSummary? { try await restore(progress: progress) }
}

actor LibraryFolderService: LibraryFolderServing {
    private let store: any FolderBookmarkStoring
    private let access: any FolderAccessProviding
    private let scanner: any FolderScanning

    init(
        store: any FolderBookmarkStoring = FolderBookmarkStore(),
        access: any FolderAccessProviding = SecurityScopedFolderAccess(),
        scanner: any FolderScanning = AudioFolderScanner()
    ) {
        self.store = store
        self.access = access
        self.scanner = scanner
    }

    func restore(progress: LibraryProgressHandler? = nil) async throws -> LibraryFolderSummary? {
        let data: Data?
        do { data = try store.load() }
        catch { throw LibraryFolderError.bookmarkUnreadable }
        guard let data else { return nil }

        let resolved: ResolvedFolder
        do { resolved = try access.resolveBookmark(data) }
        catch { throw LibraryFolderError.authorizationInvalid }
        return try await scanAndSave(resolved.url, saveBookmark: resolved.isStale, existingBookmark: data, progress: progress)
    }

    func select(_ url: URL, progress: LibraryProgressHandler? = nil) async throws -> LibraryFolderSummary {
        try await scanAndSave(url, saveBookmark: true, progress: progress)
    }

    private func scanAndSave(_ url: URL, saveBookmark: Bool, existingBookmark: Data? = nil, progress: LibraryProgressHandler?) async throws -> LibraryFolderSummary {
        try Task.checkCancellation()
        guard access.startAccess(to: url) else { throw LibraryFolderError.authorizationInvalid }
        defer { access.stopAccess(to: url) }

        await progress?(.enumerating)
        let scan = try await scanner.scan(url, progress: { update in
            await progress?(.discovering(found: update.found, visited: update.visited))
        })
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
