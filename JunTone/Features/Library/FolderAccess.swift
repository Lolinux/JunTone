import Foundation

struct ResolvedFolder: Sendable {
    let url: URL
    let isStale: Bool
}

protocol FolderAccessProviding: Sendable {
    func createBookmark(for url: URL) throws -> Data
    func resolveBookmark(_ data: Data) throws -> ResolvedFolder
    func startAccess(to url: URL) -> Bool
    func stopAccess(to url: URL)
}

struct SecurityScopedFolderAccess: FolderAccessProviding {
    func createBookmark(for url: URL) throws -> Data {
        do {
            return try url.bookmarkData(
                options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            let failure = error as NSError
            AppLog.library.error("Bookmark creation failed: domain=\(failure.domain, privacy: .public) code=\(failure.code)")
            throw error
        }
    }

    func resolveBookmark(_ data: Data) throws -> ResolvedFolder {
        var isStale = false
        do {
            let url = try URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope, .withoutUI, .withoutMounting],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            return ResolvedFolder(url: url, isStale: isStale)
        } catch {
            let failure = error as NSError
            AppLog.library.error("Bookmark resolution failed: domain=\(failure.domain, privacy: .public) code=\(failure.code)")
            throw error
        }
    }

    func startAccess(to url: URL) -> Bool {
        let acquired = url.startAccessingSecurityScopedResource()
        if !acquired { AppLog.library.error("Security-scoped access acquisition failed") }
        return acquired
    }

    func stopAccess(to url: URL) {
        url.stopAccessingSecurityScopedResource()
    }
}

protocol FolderBookmarkStoring: Sendable {
    func load() throws -> Data?
    func save(_ data: Data) throws
}

struct FolderBookmarkStore: FolderBookmarkStoring {
    let fileURL: URL

    init(fileURL: URL = URL.applicationSupportDirectory
        .appending(path: "JunTone/LibraryFolder.bookmark")) {
        self.fileURL = fileURL
    }

    func load() throws -> Data? {
        do {
            return try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    func save(_ data: Data) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: .atomic)
    }
}

enum LibraryFolderError: LocalizedError, Equatable {
    case authorizationInvalid
    case folderUnavailable
    case bookmarkUnreadable
    case bookmarkSaveFailed

    var errorDescription: String? {
        switch self {
        case .authorizationInvalid:
            "无法取得音乐文件夹访问权限。请完全退出并重新打开钧天，再重试；如仍失败，请重新选择音乐文件夹。"
        case .folderUnavailable:
            "音乐文件夹不存在或无法读取，请检查位置或重新选择。"
        case .bookmarkUnreadable:
            "无法读取已保存的目录授权，请重新选择音乐文件夹。"
        case .bookmarkSaveFailed:
            "无法保存文件夹访问权限，请检查可用磁盘空间后重试。"
        }
    }
}
