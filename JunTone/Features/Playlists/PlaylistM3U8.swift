import Foundation

struct PlaylistImportEntry: Equatable, Sendable {
    let path: String
    let title: String?
}

enum PlaylistTransferError: LocalizedError, Equatable {
    case invalidFile, invalidExport, streamManifest, tooLarge, unavailablePath(Int), cueTrack(Int), notInLibrary, alreadyInList, cannotRelink

    var errorDescription: String? {
        switch self {
        case .invalidFile: "无法读取播放列表。请选择 UTF-8 编码的 M3U8 或 M3U 文件。"
        case .invalidExport: "请使用 .m3u8 扩展名保存播放列表。"
        case .streamManifest: "这个文件是流媒体清单。请选择本地音乐播放列表。"
        case .tooLarge: "播放列表超过 20,000 首或 8 MiB，无法处理。"
        case .unavailablePath(let position): "无法导出第 \(position) 首的路径。请先重新关联这首歌，再导出。"
        case .cueTrack(let position): "第 \(position) 首是 CUE 分轨。M3U8 导出无法保留分轨的起止位置，请在钧天的播放列表中保留这首歌。"
        case .notInLibrary: "请先将新文件所在目录加入音乐库或更新音乐库，再重新关联。"
        case .alreadyInList: "这首歌已经在当前播放列表中。请选择其他文件。"
        case .cannotRelink: "这条歌曲引用已发生变化，请刷新后重试。"
        }
    }
}

enum PlaylistM3U8 {
    static let maximumBytes = 8 * 1024 * 1024
    static let maximumEntries = 20_000

    static func decode(_ data: Data, relativeTo directory: URL) throws -> [PlaylistImportEntry] {
        guard data.count <= maximumBytes else { throw PlaylistTransferError.tooLarge }
        guard var text = String(data: data, encoding: .utf8), !text.contains("\0") else { throw PlaylistTransferError.invalidFile }
        if text.first == "\u{feff}" { text.removeFirst() }
        var entries: [PlaylistImportEntry] = []
        var title: String?
        var hasHeader = false
        for line in text.split(whereSeparator: \.isNewline) {
            try Task.checkCancellation()
            if line.allSatisfy(\.isWhitespace) { continue }
            if line.hasPrefix("#EXT-X-") { throw PlaylistTransferError.streamManifest }
            if line == "#EXTM3U" { hasHeader = true }
            if line.hasPrefix("#EXTINF:"), let comma = line.firstIndex(of: ",") {
                let value = line[line.index(after: comma)...].trimmingCharacters(in: .whitespaces)
                title = value.isEmpty ? nil : value
            }
            if line.hasPrefix("#") { continue }
            guard entries.count < maximumEntries else { throw PlaylistTransferError.tooLarge }
            let path = referencePath(String(line), relativeTo: directory)
            let fallback = URL(fileURLWithPath: path.replacingOccurrences(of: "\\", with: "/")).deletingPathExtension().lastPathComponent
            entries.append(PlaylistImportEntry(path: path, title: title ?? fallback))
            title = nil
        }
        guard hasHeader || !entries.isEmpty else { throw PlaylistTransferError.invalidFile }
        return entries
    }

    static func encode(_ playlist: SavedPlaylist, folders: [MusicFolder], relativeTo directory: URL) throws -> Data {
        guard playlist.items.count <= maximumEntries else { throw PlaylistTransferError.tooLarge }
        let locations = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.location) })
        var content = Data("#EXTM3U\n".utf8)
        let base = directory.standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        for (position, item) in playlist.items.enumerated() {
            try Task.checkCancellation()
            guard !CUETrack.isReference(item.track.relativePath) else { throw PlaylistTransferError.cueTrack(position + 1) }
            let livePath = item.track.sourceID.flatMap { locations[$0] }.flatMap { localPath(root: $0, relative: item.track.relativePath) }
            guard let path = item.isUnlinked ? item.pathHint : (livePath ?? item.pathHint), validReference(path) else {
                throw PlaylistTransferError.unavailablePath(position + 1)
            }
            let output = path.hasPrefix(prefix) ? "./" + path.dropFirst(prefix.count) : path
            if let title = item.title, !title.isEmpty {
                let line = title.split(whereSeparator: \.isNewline).joined(separator: " ").replacingOccurrences(of: "\0", with: "")
                content.append(contentsOf: "#EXTINF:-1,\(line)\n".utf8)
            }
            content.append(contentsOf: output.utf8)
            content.append(0x0a)
            guard content.count <= maximumBytes else { throw PlaylistTransferError.tooLarge }
        }
        return content
    }

    static func validReference(_ path: String) -> Bool {
        !path.isEmpty && !path.contains("\0") && !path.hasPrefix("#") && !path.contains(where: \.isNewline)
    }

    static func localPath(root: String, relative: String) -> String? {
        guard root.hasPrefix("/"), !CUETrack.isReference(relative) else { return nil }
        return URL(fileURLWithPath: root, isDirectory: true).appending(path: relative).standardizedFileURL.path
    }

    private static func referencePath(_ value: String, relativeTo directory: URL) -> String {
        if value.lowercased().hasPrefix("file://"), let url = URL(string: value), url.isFileURL,
           url.host == nil || url.host == "localhost" || url.host == "" {
            return url.standardizedFileURL.path
        }
        // Keep foreign references opaque. Import never contacts a URL or opens a referenced file.
        if value.hasPrefix("\\\\") || value.dropFirst().first == ":" || value.contains("://") { return value }
        if value.hasPrefix("/") { return URL(fileURLWithPath: value).standardizedFileURL.path }
        return directory.appending(path: value).standardizedFileURL.path
    }
}

actor PlaylistFileExchange {
    func read(_ url: URL) throws -> [PlaylistImportEntry] {
        guard url.isFileURL, ["m3u8", "m3u"].contains(url.pathExtension.lowercased()) else { throw PlaylistTransferError.invalidFile }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw PlaylistTransferError.invalidFile }
        let file = try FileHandle(forReadingFrom: url)
        var data = Data()
        do {
            while let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                guard data.count + chunk.count <= PlaylistM3U8.maximumBytes else { throw PlaylistTransferError.tooLarge }
                data.append(chunk)
            }
        } catch {
            try? file.close()
            throw error
        }
        try file.close()
        return try PlaylistM3U8.decode(data, relativeTo: url.deletingLastPathComponent())
    }

    func write(_ list: SavedPlaylist, folders: [MusicFolder], to url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "m3u8" else { throw PlaylistTransferError.invalidExport }
        let data = try PlaylistM3U8.encode(list, folders: folders, relativeTo: url.deletingLastPathComponent())
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
    }
}
