import Foundation

/// A name-only index; file contents are read only for a chosen match.
struct LyricsFileIndex: Sendable {
    private var byName: [String: [LyricsCandidate]] = [:]
    static func key(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    static func build(at root: URL) throws -> Self {
        try Task.checkCancellation()
        var result = Self(), failed = false, visited = 0
        guard let enumerator = FileManager.default.enumerator(at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in failed = true; return false }) else { throw LyricsError.unavailable }
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            visited += 1
            guard visited <= 100_000 else { throw LyricsError.scanLimit }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
            guard values.isRegularFile == true, url.pathExtension.lowercased() == "lrc" else { continue }
            let path = url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            result.byName[key(url.deletingPathExtension().lastPathComponent), default: []].append(LyricsCandidate(relativePath: path))
        }
        guard !failed else { throw LyricsError.unavailable }
        return result
    }
    func candidates(for request: LyricsRequest, excluding skip: (LyricsCandidate) -> Bool = { _ in false }) -> [LyricsCandidate] {
        let artist = request.artist.map(Self.key)
        let title = Self.key(request.title)
        let basename = Self.key(request.track.title)
        let names = Set([title, basename] + (artist.map { ["\($0) - \(title)"] } ?? []))
        let all = names.flatMap { byName[$0] ?? [] }.filter { !skip($0) }
        let preferred = all.filter { candidate in
            let url = URL(fileURLWithPath: candidate.relativePath)
            let stem = Self.key(url.deletingPathExtension().lastPathComponent)
            if let artist, !artist.isEmpty {
                return stem == "\(artist) - \(title)" || (Self.key(url.deletingLastPathComponent().lastPathComponent) == artist && stem == title)
            }
            return false
        }
        // Multiple versions at the same rank stay ambiguous, including different artists.
        return Array(Set((preferred.isEmpty ? all : preferred).map(\.relativePath))).sorted().map(LyricsCandidate.init)
    }
}
