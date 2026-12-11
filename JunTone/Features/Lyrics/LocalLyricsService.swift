import Foundation
import CryptoKit

actor LocalLyricsService: LyricsServing {
    private let store: any LyricsSettingsStoring
    private let access: any FolderAccessProviding
    private let files: any PlaybackFileProviding
    private let embedded: any EmbeddedLyricsReading
    private var settings = LyricsSettings()
    private var loaded = false
    private var folderIndex: LyricsFileIndex?
    private var indexRoot: URL?

    init(store: any LyricsSettingsStoring = LyricsSettingsStore(), access: any FolderAccessProviding = SecurityScopedFolderAccess(),
         embedded: any EmbeddedLyricsReading = NativeEmbeddedLyricsReader()) {
        self.store = store; self.access = access
        self.files = PlaybackFileAccess(access: access); self.embedded = embedded
    }

    func load(_ request: LyricsRequest?) async throws -> LyricsLoadResult {
        try loadSettings()
        var result = LyricsLoadResult(folderName: settings.folder?.name, hasManual: request.map { settings.associations[$0.track.id] != nil } ?? false)
        guard let request else { return result }
        do {
            try Task.checkCancellation()
            let id = request.track.id
            if let edit = settings.edits?[id] {
                result.hasEdit = true
                let (document, renewed) = try withLocation(edit, directory: false) { try read($0) }
                if edit != renewed { var next = settings; next.edits?[id] = renewed; try save(next) }
                result.document = document
                result.source = "编辑版歌词"
                return result
            }
            if let manual = settings.associations[request.track.id] {
                let (document, renewed) = try withLocation(manual, directory: false) { try read($0) }
                if manual != renewed { var next = settings; next.associations[request.track.id] = renewed; try save(next) }
                result.document = document; result.source = "手动关联"
                return result
            }
            if request.track.cue == nil, let bookmark = request.musicBookmark {
                let location = LyricsLocation(name: "", bookmark: bookmark)
                let (document, _) = try withLocation(location, directory: true) { root -> LyricsDocument? in
                    let audio = try descendant(request.track.relativePath, of: root)
                    let parent = audio.deletingLastPathComponent()
                    let matches = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                        .filter { $0.pathExtension.lowercased() == "lrc" && LyricsFileIndex.key($0.deletingPathExtension().lastPathComponent) == LyricsFileIndex.key(audio.deletingPathExtension().lastPathComponent) }
                        .filter { !isExport($0, for: id) }
                        .sorted { $0.lastPathComponent < $1.lastPathComponent }
                    guard matches.count <= 1 else { throw LyricsError.ambiguousSidecar }
                    guard let file = matches.first else { return nil }
                    _ = try descendant(file.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/"), of: root)
                    return try read(file)
                }
                if let document { result.document = document; result.source = "同目录歌词"; return result }
            }
            if let folder = settings.folder {
                let (matches, renewed) = try withLocation(folder, directory: true) { root -> [LyricsCandidate] in
                    if folderIndex == nil || indexRoot != root {
                        folderIndex = try LyricsFileIndex.build(at: root); indexRoot = root
                    }
                    return folderIndex!.candidates(for: request) { candidate in
                        isExport(root.appending(path: candidate.relativePath), for: id)
                    }
                }
                if folder != renewed { var next = settings; next.folder = renewed; try save(next) }
                if matches.count == 1 {
                    let (document, _) = try withLocation(renewed, directory: true) { try read(descendant(matches[0].relativePath, of: $0)) }
                    result.document = document; result.source = "歌词文件夹"
                } else { result.candidates = matches }
                if result.document != nil || !result.candidates.isEmpty { return result }
            }
            if request.track.cue == nil, let bookmark = request.musicBookmark {
                let file = try await files.open(request.track, bookmark: bookmark)
                let document = try await embedded.read(file)
                try Task.checkCancellation()
                if let document { result.document = document; result.source = "内嵌歌词" }
            }
            try Task.checkCancellation()
        } catch is CancellationError { throw CancellationError() }
        catch {
            result.error = (error as? LyricsError)?.localizedDescription ?? "无法读取歌词，请检查文件或重新选择位置。"
            let failure = error as NSError
            AppLog.lyrics.error("Lyrics loading failed: domain=\(failure.domain, privacy: .public) code=\(failure.code)")
        }
        return result
    }

    func perform(_ action: LyricsAction) async throws {
        try loadSettings()
        try Task.checkCancellation()
        var next = settings
        switch action {
        case let .saveEdit(id, export, url):
            try saveEdit(export, for: id, to: url)
            return
        case .restoreOriginal(let id):
            next.edits?[id] = nil
        case .refresh: folderIndex = nil; indexRoot = nil; return
        case .folder(let url):
            next.folder = try url.map { try authorize($0, directory: true) }
        case .associate(let id, let url):
            next.associations[id] = try authorize(url, directory: false)
            next.edits?[id] = nil
        case .clearAssociation(let id): next.associations[id] = nil
        case .candidate(let id, let path):
            guard let folder = settings.folder else { throw LyricsError.access }
            let (location, renewed) = try withLocation(folder, directory: true) { root in
                let file = try descendant(path, of: root)
                _ = try read(file)
                return LyricsLocation(name: file.lastPathComponent, bookmark: try access.createBookmark(for: file))
            }
            next.folder = renewed; next.associations[id] = location
            next.edits?[id] = nil
        }
        try Task.checkCancellation()
        try save(next)
        if case .folder = action { folderIndex = nil; indexRoot = nil }
    }

    // A new sidecar could otherwise immediately win automatic matching after "restore".
    // Retain identity, not read grants or absolute paths, for older exported copies.
    private func exportID(_ url: URL) -> String {
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let inode = attributes[.systemFileNumber] as? NSNumber,
           let created = attributes[.creationDate] as? Date {
            return "\(inode)-\(created.timeIntervalSinceReferenceDate.bitPattern)"
        }
        return Data(SHA256.hash(data: Data(url.standardizedFileURL.path.utf8))).base64EncodedString()
    }

    private func isExport(_ url: URL, for id: String) -> Bool {
        guard let files = settings.exportedFiles?[id] else { return false }
        return files.contains(exportID(url))
    }

    private func saveEdit(_ export: LyricExport, for id: String, to url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "lrc" else { throw LyricsError.invalidPath }
        let data = try export.encoded()
        try Task.checkCancellation()
        guard access.startAccess(to: url) else { throw LyricsError.access }
        defer { access.stopAccess(to: url) }
        // Exclusive creation protects originals, symlinks and files created after the save panel closed.
        do { try data.write(to: url, options: .withoutOverwriting) }
        catch CocoaError.fileWriteFileExists { throw LyricEditError.existing }
        catch { throw LyricEditError.write }
        do {
            _ = try read(url)
            let location = LyricsLocation(name: url.lastPathComponent, bookmark: try access.createBookmark(for: url))
            var next = settings
            if next.edits == nil { next.edits = [:] }
            if next.exportedFiles == nil { next.exportedFiles = [:] }
            next.edits?[id] = location
            next.exportedFiles?[id, default: []].insert(exportID(url))
            try save(next)
        } catch {
            throw LyricEditError.association
        }
    }

    private func loadSettings() throws {
        guard !loaded else { return }
        settings = try store.load(); loaded = true
    }
    private func save(_ next: LyricsSettings) throws { try store.save(next); settings = next }

    private func authorize(_ url: URL, directory: Bool) throws -> LyricsLocation {
        guard access.startAccess(to: url) else { throw LyricsError.access }
        defer { access.stopAccess(to: url) }
        try validate(url, directory: directory)
        if !directory { _ = try read(url) }
        return LyricsLocation(name: url.lastPathComponent, bookmark: try access.createBookmark(for: url))
    }

    private func withLocation<T>(_ location: LyricsLocation, directory: Bool, body: (URL) throws -> T) throws -> (T, LyricsLocation) {
        let resolved: ResolvedFolder
        do { resolved = try access.resolveBookmark(location.bookmark) } catch { throw LyricsError.access }
        guard access.startAccess(to: resolved.url) else { throw LyricsError.access }
        defer { access.stopAccess(to: resolved.url) }
        try validate(resolved.url, directory: directory)
        var renewed = location
        if resolved.isStale { renewed.bookmark = try access.createBookmark(for: resolved.url) }
        return (try body(resolved.url.standardizedFileURL), renewed)
    }

    private func validate(_ url: URL, directory: Bool) throws {
        let values: URLResourceValues
        do { values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]) }
        catch { throw LyricsError.unavailable }
        guard values.isSymbolicLink != true,
              directory ? values.isDirectory == true : values.isRegularFile == true && url.pathExtension.lowercased() == "lrc" else { throw LyricsError.invalidPath }
    }

    private func descendant(_ path: String, of root: URL) throws -> URL {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty, !components.contains(where: { $0 == ".." || $0 == "." || $0.isEmpty }) else { throw LyricsError.invalidPath }
        let file = root.appending(path: path).standardizedFileURL
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let canonical = file.resolvingSymlinksInPath().standardizedFileURL
        guard canonical.pathComponents.count > canonicalRoot.pathComponents.count, canonical.pathComponents.starts(with: canonicalRoot.pathComponents) else { throw LyricsError.invalidPath }
        return file
    }

    private func read(_ url: URL) throws -> LyricsDocument {
        try Task.checkCancellation()
        try validate(url, directory: false)
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) } catch { throw LyricsError.unavailable }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: LyricsDocument.maximumBytes + 1) ?? Data()
        try Task.checkCancellation()
        return try LyricsDocument.parse(data)
    }
}
