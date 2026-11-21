import AVFoundation
import Foundation

struct CUETrack: Codable, Equatable, Sendable {
    let audioPath: String
    let number: Int
    let start: Int64
    let end: Int64?
    let sourceDuration: TimeInterval
    let title: String?
    let artist: String?
    let album: String?
    let albumArtist: String?

    static let framesPerSecond = 75.0

    // Reserve an identity that cannot be an indexed audio filename. Saved lists,
    // recent plays and sessions can resolve this key without storing a file path.
    static func isReference(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard parts.count >= 2, let last = parts.last, last.hasPrefix("track-"),
              let number = Int(last.dropFirst(6)), (1...99).contains(number) else { return false }
        return parts[parts.count - 2].lowercased().hasSuffix(".cue")
    }

    var isValid: Bool {
        (1...99).contains(number) && start >= 0 &&
        sourceDuration.isFinite && Double(start) / Self.framesPerSecond < sourceDuration &&
        (end.map { $0 > start && Double($0) / Self.framesPerSecond < sourceDuration } ?? true)
    }

    func matchesReference(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        let audioParts = audioPath.split(separator: "/", omittingEmptySubsequences: false)
        return Self.isReference(path) && parts.last == "track-\(number)" &&
            parts.dropLast(2).elementsEqual(audioParts.dropLast()) &&
            !audioParts.contains { $0.isEmpty || $0 == "." || $0 == ".." } &&
            !audioPath.contains("\0") && URL(fileURLWithPath: audioPath).pathExtension.lowercased() == "flac"
    }

    func metadata(from file: TrackMetadata) -> TrackMetadata {
        TrackMetadata(title: title ?? "第 \(number) 轨", artist: artist ?? file.artist, album: album ?? file.album,
                      artwork: file.artwork, hasReadWarning: file.hasReadWarning,
                      albumArtist: albumArtist ?? file.albumArtist ?? file.artist, discNumber: file.discNumber, trackNumber: number)
    }
}

struct CUESheet {
    struct Track {
        let number: Int
        var title: String?
        var artist: String?
        var start: Int64?
    }

    enum ParseError: Error { case unsupported }

    private static let maximumBytes = 256 * 1024
    private(set) var audioName: String?
    private(set) var title: String?
    private(set) var artist: String?
    private(set) var tracks: [Track] = []

    static func parse(_ data: Data) throws -> CUESheet {
        guard data.count <= maximumBytes else { throw ParseError.unsupported }
        let hasUTF16BOM = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
        guard let text = String(data: data, encoding: hasUTF16BOM ? .utf16 : .utf8), !text.contains("\0") else {
            throw ParseError.unsupported
        }
        var result = CUESheet()
        for line in text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}")).split(whereSeparator: \.isNewline) {
            try Task.checkCancellation()
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard let command = fields.first?.uppercased() else { continue }
            let argument = fields.count == 2 ? fields[1] : ""
            try result.consume(command, argument)
        }
        guard result.audioName != nil, !result.tracks.isEmpty else { throw ParseError.unsupported }
        var previous: Int64 = -1
        for track in result.tracks {
            guard let start = track.start, start > previous else { throw ParseError.unsupported }
            previous = start
        }
        return result
    }

    private mutating func consume(_ command: String, _ argument: Substring) throws {
        switch command {
        case "FILE":
            guard audioName == nil, tracks.isEmpty else { throw ParseError.unsupported }
            let (name, remainder) = Self.value(argument)
            guard let name, !name.contains("/"), !name.contains("\\"),
                  ["WAVE", "FLAC"].contains(remainder.uppercased()),
                  URL(fileURLWithPath: name).pathExtension.lowercased() == "flac" else { throw ParseError.unsupported }
            audioName = name
        case "TRACK":
            let tokens = argument.split(whereSeparator: \.isWhitespace)
            guard audioName != nil, tokens.count == 2, let number = Int(tokens[0]), (1...99).contains(number),
                  number > (tracks.last?.number ?? 0), tokens[1].uppercased() == "AUDIO" else { throw ParseError.unsupported }
            tracks.append(Track(number: number))
        case "INDEX":
            let tokens = argument.split(whereSeparator: \.isWhitespace)
            guard !tracks.isEmpty, tokens.count == 2, let index = Int(tokens[0]), (0...99).contains(index),
                  let frame = Self.frames(tokens[1]) else { throw ParseError.unsupported }
            if index == 1 {
                guard tracks[tracks.count - 1].start == nil else { throw ParseError.unsupported }
                tracks[tracks.count - 1].start = frame
            }
        case "TITLE", "PERFORMER":
            let value = argument.hasPrefix("\"") ? Self.value(argument).0 : String(argument).trimmingCharacters(in: .whitespaces)
            guard let value, !value.isEmpty, value.utf8.count <= 1024 else { return }
            if tracks.isEmpty {
                if command == "TITLE" { title = value } else { artist = value }
            } else if command == "TITLE" {
                tracks[tracks.count - 1].title = value
            } else {
                tracks[tracks.count - 1].artist = value
            }
        default: break
        }
    }

    private static func frames(_ timestamp: Substring) -> Int64? {
        let parts = timestamp.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, let minutes = Int64(parts[0]), (0...100_000).contains(minutes),
              let seconds = Int64(parts[1]), (0...59).contains(seconds),
              let frames = Int64(parts[2]), (0...74).contains(frames) else { return nil }
        return (minutes * 60 + seconds) * 75 + frames
    }

    private static func value(_ argument: Substring) -> (String?, String) {
        if argument.first == "\"" {
            let quoted = argument.dropFirst()
            guard let end = quoted.firstIndex(of: "\"") else { return (nil, "") }
            return (String(quoted[..<end]), quoted[quoted.index(after: end)...].trimmingCharacters(in: .whitespaces))
        }
        let tokens = argument.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        return (tokens.first.map(String.init), tokens.count == 2 ? tokens[1].trimmingCharacters(in: .whitespaces) : "")
    }
}

extension CUESheet {
    static func expand(_ discovery: FolderScanResult, root: URL, previous: FolderScanResult?) throws -> FolderScanResult {
        guard !discovery.cueSheets.isEmpty else { return discovery }
        let audioPaths = Set(discovery.tracks.map(\.relativePath))
        var candidates: [String: [(path: String, sheet: CUESheet)]] = [:]
        for (path, fingerprint) in discovery.cueSheets {
            try Task.checkCancellation()
            let url = root.appending(path: path)
            guard (try? LibraryFileFingerprint.read(url)) == fingerprint else { throw LibraryIndexError.fileChangedDuringScan }
            do {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let sheet = try parse(file.read(upToCount: maximumBytes + 1) ?? Data())
                guard let name = sheet.audioName else { continue }
                let prefix = path.lastIndex(of: "/").map { path[...$0] } ?? ""
                let audio = String(prefix) + name
                if audioPaths.contains(audio) { candidates[audio, default: []].append((path, sheet)) }
            } catch is CancellationError { throw CancellationError() }
            catch { AppLog.library.warning("Ignoring an unsupported or unreadable CUE sheet") }
        }
        var durations: [String: TimeInterval] = [:]
        for track in previous?.tracks ?? [] {
            if let cue = track.cue, let fingerprint = discovery.fingerprints[cue.audioPath],
               previous?.fingerprints[track.id] == fingerprint {
                durations[cue.audioPath] = cue.sourceDuration
            }
        }
        var tracks: [LibraryTrack] = []
        var fingerprints = discovery.fingerprints
        for file in discovery.tracks {
            try Task.checkCancellation()
            let path = file.relativePath
            let sheets = candidates[path, default: []]
            let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            let matching = sheets.filter { URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent == stem }
            let choice = sheets.count == 1 ? sheets.first : (matching.count == 1 ? matching.first : nil)
            if let choice, let duration = durations[path] ?? sourceDuration(at: root.appending(path: path)),
               let parts = choice.sheet.split(path: choice.path, audio: path, duration: duration) {
                tracks.append(contentsOf: parts)
                if let fingerprint = fingerprints.removeValue(forKey: path) {
                    for part in parts { fingerprints[part.id] = fingerprint }
                }
            } else {
                tracks.append(file)
            }
        }
        return FolderScanResult(audioCount: tracks.count, skippedItemCount: discovery.skippedItemCount,
                                tracks: tracks, fingerprints: fingerprints)
    }

    private static func sourceDuration(at url: URL) -> TimeInterval? {
        do {
            _ = try SupportedAudioFormat.inspect(url)
            let file = try AVAudioFile(forReading: url)
            let duration = Double(file.length) / file.processingFormat.sampleRate
            return duration.isFinite && duration > 0 ? duration : nil
        } catch { return nil }
    }

    private func split(path: String, audio: String, duration: TimeInterval) -> [LibraryTrack]? {
        var parts: [LibraryTrack] = []
        for (index, track) in tracks.enumerated() {
            guard let start = track.start else { return nil }
            let end = index + 1 < tracks.count ? tracks[index + 1].start : nil
            let cue = CUETrack(audioPath: audio, number: track.number, start: start, end: end, sourceDuration: duration,
                               title: track.title, artist: track.artist ?? artist, album: title, albumArtist: artist)
            guard cue.isValid else { return nil }
            parts.append(LibraryTrack(relativePath: path + "/track-\(track.number)", cue: cue))
        }
        return parts
    }
}
