import Foundation

/// Immutable ownership of one acquired scope. The audio engine retains it while loaded.
final class ScopedAudioFile: Sendable {
    let url: URL
    let cue: CUETrack?
    private let root: URL
    private let access: any FolderAccessProviding

    init(url: URL, root: URL, access: any FolderAccessProviding, cue: CUETrack? = nil) {
        self.url = url
        self.root = root
        self.access = access
        self.cue = cue
    }

    deinit { access.stopAccess(to: root) }
}

protocol PlaybackFileProviding: Sendable {
    func open(_ track: LibraryTrack, bookmark: Data) async throws -> ScopedAudioFile
}

actor PlaybackFileAccess: PlaybackFileProviding {
    private let access: any FolderAccessProviding

    init(access: any FolderAccessProviding = SecurityScopedFolderAccess()) {
        self.access = access
    }

    func inspect(_ track: LibraryTrack, bookmark: Data) async throws -> SupportedAudioFormat.Info {
        let lease = try await open(track, bookmark: bookmark)
        return try withExtendedLifetime(lease) {
            try SupportedAudioFormat.inspect(lease.url, includeTechnicalDetails: true)
        }
    }

    func open(_ track: LibraryTrack, bookmark: Data) async throws -> ScopedAudioFile {
        try Task.checkCancellation()
        if let cue = track.cue {
            guard cue.isValid, cue.matchesReference(track.relativePath) else { throw PlaybackError.fileUnavailable }
        } else if CUETrack.isReference(track.relativePath) {
            throw PlaybackError.fileUnavailable
        }
        let resolved: ResolvedFolder
        do { resolved = try access.resolveBookmark(bookmark) }
        catch { throw PlaybackError.accessDenied }
        guard access.startAccess(to: resolved.url) else { throw PlaybackError.accessDenied }
        do {
            let parts = track.audioPath.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.isEmpty, !track.audioPath.contains("\0"),
                  !parts.contains(where: { $0 == ".." || $0 == "." || $0.isEmpty }) else {
                throw PlaybackError.fileUnavailable
            }
            let root = resolved.url.resolvingSymlinksInPath().standardizedFileURL
            let file = root.appending(path: track.audioPath)
            let canonical = file.resolvingSymlinksInPath().standardizedFileURL
            guard canonical.pathComponents.count > root.pathComponents.count,
                  canonical.pathComponents.starts(with: root.pathComponents) else {
                throw PlaybackError.fileUnavailable
            }
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw PlaybackError.fileUnavailable
            }
            try Task.checkCancellation()
            return ScopedAudioFile(url: file, root: resolved.url, access: access, cue: track.cue)
        } catch {
            access.stopAccess(to: resolved.url)
            if error is CancellationError { throw error }
            throw PlaybackError.fileUnavailable
        }
    }
}

enum PlaybackError: LocalizedError, Equatable {
    case accessDenied, sourceUnavailable, fileUnavailable, cannotDecode, cannotPlay, invalidSeek, outputUnavailable

    var errorDescription: String? {
        switch self {
        case .accessDenied: LibraryFolderError.authorizationInvalid.localizedDescription
        case .sourceUnavailable: "歌曲来源暂不可用，请检查音乐文件夹的连接或授权。"
        case .fileUnavailable: "歌曲文件不存在或无法读取，请重新扫描音乐目录。"
        case .cannotDecode: "无法读取这首歌曲，文件可能已损坏或编码不受支持。"
        case .cannotPlay: "无法开始播放，请检查音频输出设备后重试。"
        case .outputUnavailable: "音频输出不可用，请在音量菜单中选择其他设备。"
        case .invalidSeek: "无法跳转到指定位置，请重试。"
        }
    }
}
