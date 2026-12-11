import CryptoKit
import Foundation

struct ReplayGainResult: Equatable, Sendable {
    enum Source: String, Sendable {
        case tag = "文件标签"
        case analysis = "本地分析"
        case cache = "本地缓存"
    }
    let mode: ReplayGainMode
    let adjustment: ReplayGainAdjustment
    let source: Source
    let fallback: Bool
}

struct LoudnessCache: Sendable {
    var directory = URL.cachesDirectory.appending(path: "JunTone/Loudness-v1", directoryHint: .isDirectory)

    private struct Entry: Codable {
        let size: Int64
        let modified: TimeInterval
        let measurement: LoudnessMeasurement
    }

    private func url(for file: ScopedAudioFile) -> URL {
        var key = file.url.standardizedFileURL.path
        if let cue = file.cue { key += "\0\(cue.start):\(cue.end ?? -1)" }
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: digest + ".plist")
    }

    func read(_ file: ScopedAudioFile, fingerprint: LibraryFileFingerprint) -> LoudnessMeasurement? {
        let path = url(for: file)
        do {
            let entry = try PropertyListDecoder().decode(Entry.self, from: Data(contentsOf: path))
            let value = entry.measurement
            guard entry.size == fingerprint.size, entry.modified == fingerprint.modified,
                  value.peak.isFinite, value.peak >= 0, value.peak <= 64,
                  value.blocks.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
            return value
        } catch CocoaError.fileReadNoSuchFile { return nil }
        catch {
            AppLog.persistence.warning("Ignoring unreadable loudness cache entry")
            return nil
        }
    }

    func write(_ measurement: LoudnessMeasurement, for file: ScopedAudioFile, fingerprint: LibraryFileFingerprint) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let entry = Entry(size: fingerprint.size, modified: fingerprint.modified, measurement: measurement)
            try PropertyListEncoder().encode(entry).write(to: url(for: file), options: .atomic)
        } catch {
            AppLog.persistence.warning("Could not save loudness measurement")
        }
    }
}

struct ReplayGainAnalysis: Sendable {
    let track: LibraryTrack
    let file: ScopedAudioFile
    let library: MusicLibrarySnapshot
    var files: any PlaybackFileProviding = PlaybackFileAccess()
    var cache = LoudnessCache()

    /// The playback path can check tags and cached blocks but never decodes the
    /// entire recording. A cold miss is resumed separately at utility priority.
    @concurrent
    func resolve(_ mode: ReplayGainMode, cachedOnly: Bool,
                 progress: @Sendable (Double) async -> Void = { _ in }) async throws -> ReplayGainResult? {
        guard mode != .off else { return nil }
        try Task.checkCancellation()
        let deadline = ContinuousClock.now + .milliseconds(100)
        let tags = try await readTags(file)
        let album = library.metadata[track.id].flatMap(LibraryAlbumID.init(metadata:))
        let fallback = mode == .album && album == nil && tags.album == nil
        let useAlbum = mode == .album && !fallback
        func result(_ adjustment: ReplayGainAdjustment, _ source: ReplayGainResult.Source) -> ReplayGainResult {
            ReplayGainResult(mode: mode, adjustment: adjustment, source: source, fallback: fallback)
        }
        if !useAlbum, let tagged = tags.track { return result(tagged, .tag) }

        var members = [track]
        if useAlbum, let album {
            for item in library.tracks where item.id != track.id && !library.excludedIDs.contains(item.id) {
                try Task.checkCancellation()
                if let metadata = library.metadata[item.id], LibraryAlbumID(metadata: metadata) == album {
                    members.append(item)
                }
            }
        }
        let bookmarks = library.playbackBookmarks
        func open(_ member: LibraryTrack) async throws -> ScopedAudioFile {
            if member.id == track.id { return file }
            guard let id = member.sourceID, let bookmark = bookmarks[id] else { throw PlaybackError.sourceUnavailable }
            return try await files.open(member, bookmark: bookmark)
        }

        // Accept album tags only when all members agree. Starting from any
        // track must produce the same gain, even with partially tagged albums.
        var requested = useAlbum ? tags.albumGain : tags.trackGain
        if useAlbum, let gain = requested {
            var peak = tags.album?.peak
            for member in members.dropFirst() {
                try Task.checkCancellation()
                if cachedOnly && ContinuousClock.now > deadline { return nil }
                let other = try await readTags(open(member))
                guard other.albumGain == gain else { requested = nil; break }
                if let current = peak, let next = other.album?.peak { peak = max(current, next) }
                else { peak = nil }
            }
            if let requested, let peak, let adjustment = ReplayGainAdjustment(requested: requested, peak: peak) {
                return result(adjustment, .tag)
            }
        }

        var measurements = [LoudnessMeasurement]()
        var source = ReplayGainResult.Source.cache
        for (index, member) in members.enumerated() {
            try Task.checkCancellation()
            if cachedOnly && ContinuousClock.now > deadline { return nil }
            let lease = try await open(member)
            let fingerprint = try LibraryFileFingerprint.read(lease.url)
            if let fingerprint, let hit = cache.read(lease, fingerprint: fingerprint) {
                measurements.append(hit)
                continue
            }
            guard !cachedOnly else { return nil }
            source = .analysis
            let count = Double(members.count)
            let measurement = try await measure(lease) { fraction in
                await progress((Double(index) + fraction) / count)
            }
            try Task.checkCancellation()
            if let fingerprint {
                guard try LibraryFileFingerprint.read(lease.url) == fingerprint else { throw PlaybackError.fileUnavailable }
                cache.write(measurement, for: lease, fingerprint: fingerprint)
            }
            measurements.append(measurement)
        }

        // A gain without a peak may still be used after measuring the peak.
        if let gain = requested,
           let peak = measurements.map(\.peak).max(),
           let value = ReplayGainAdjustment(requested: gain, peak: peak) {
            return result(value, .tag)
        }
        return LoudnessMeasurement.combined(measurements).map { result($0, source) }
    }

    private func readTags(_ lease: ScopedAudioFile) async throws -> ReplayGainTags {
        // Whole-file track tags cannot describe a CUE segment.
        guard lease.cue == nil else { return ReplayGainTags([:]) }
        defer { withExtendedLifetime(lease) {} }
        do { return try await ReplayGainTags.read(lease.url) }
        catch {
            try Task.checkCancellation()
            AppLog.metadata.warning("ReplayGain tags unavailable, using local measurement")
            return ReplayGainTags([:])
        }
    }

    private func measure(_ lease: ScopedAudioFile, progress: @Sendable (Double) async -> Void) async throws -> LoudnessMeasurement {
        let reader = try PCMFileReader(lease)
        defer { reader.close() }
        let meter = try LoudnessMeter(format: reader.format)
        var last = ContinuousClock.now
        while let buffer = try reader.readNext() {
            try Task.checkCancellation()
            try meter.append(buffer)
            if last.duration(to: .now) >= .milliseconds(120) {
                await progress(Double(reader.position) / Double(reader.length))
                last = .now
            }
        }
        guard reader.position == reader.length else { throw PlaybackError.cannotDecode }
        await progress(1)
        return meter.measurement
    }
}
