import AVFoundation
import Foundation

/// Developer-only: compile with application sources, excluding JunToneApp.swift.
/// Manifest/media stay private. Direct-file results do not prove sandbox grants.
@main
@MainActor
struct AcceptanceProbe {
    struct Sample: Decodable {
        let id: String
        let path: String
        let origin: String
        let kind: String
        let tagged: Bool
        let positive: Bool
        let warningExpected: Bool?
        var url: URL { URL(fileURLWithPath: path) }
    }
    struct Failure: Error { let stage: String }
    static func check(_ value: Bool, _ stage: String) throws {
        if !value { throw Failure(stage: stage) }
    }
    static func lease(_ sample: Sample) -> ScopedAudioFile {
        ScopedAudioFile(url: sample.url, root: sample.url.deletingLastPathComponent(), access: DirectAccess())
    }
    static func main() async {
        do { try await run() }
        catch {
            print("FAIL: \((error as? Failure)?.stage ?? "operation failed; private file details omitted")")
            exit(1)
        }
    }
    static func run() async throws {
        guard (3...4).contains(CommandLine.arguments.count) else { throw Failure(stage: "usage: acceptance-probe MANIFEST_JSON REPORT_JSON [--soak]") }
        let samples = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        try check(!samples.isEmpty && Set(samples.map(\.id)).count == samples.count, "manifest identity")
        var report: [String: Any] = ["scope": "developer direct-file probe; real-copy/transcode origins declared; not sandbox or subjective listening"]
        let reader = NativeTrackMetadataReader()
        var records: [[String: Any]] = []
        let engine = NativeAudioEngine(volume: 0)
        for sample in samples {
            if !sample.positive {
                var rejected = false
                do {
                    let decoder = try PCMFileReader(lease(sample))
                    defer { decoder.close() }
                    while try decoder.readNext() != nil { try Task.checkCancellation() }
                } catch { if error is CancellationError { throw error }; rejected = true }
                try check(rejected, sample.id + " invalid audio was accepted to EOF")
                records.append(["id": sample.id, "origin": sample.origin, "invalid_rejected": true])
                print("PASS \(sample.id): invalid audio rejected")
                continue
            }
            let format = try SupportedAudioFormat.inspect(sample.url)
            let tags = try await reader.read(lease(sample))
            if sample.tagged { try check(tags.title != nil && tags.artist != nil && tags.album != nil, sample.id + " tags missing") }
            else { try check(tags.title == nil && tags.artwork == nil, sample.id + " fallback fixture is not untagged") }
            if let expected = sample.warningExpected { try check(tags.hasReadWarning == expected, sample.id + " metadata warning") }
            let decoder = try PCMFileReader(lease(sample))
            let duration = decoder.duration
            var frames: Int64 = 0
            while let buffer = try decoder.readNext() {
                try check(buffer.frameLength > 0 && buffer.frameLength <= PCMFileReader.bufferFrames, sample.id + " bounded PCM")
                frames += Int64(buffer.frameLength)
                try Task.checkCancellation()
            }
            try check(frames == decoder.length && decoder.position == decoder.length, sample.id + " full decode length")
            _ = try decoder.seek(to: duration / 2)
            try check(try decoder.readNext() != nil, sample.id + " seek after EOF")
            decoder.close()
            let loaded = try await engine.load(lease(sample))
            let prepared = await engine.decodedFrameCount
            try check(prepared <= Int64(PCMFileReader.bufferFrames) * Int64(NativeAudioEngine.maximumQueuedBuffers), sample.id + " preroll budget")
            _ = try await engine.play()
            try await progress(engine, beyond: 0, stage: sample.id + " first play")
            let paused = await engine.pause()
            try await Task.sleep(for: .milliseconds(100))
            let frozen = await engine.snapshot()
            try check(frozen.state == .paused && abs(frozen.position - paused.position) < 0.001, sample.id + " pause")
            let sought = try await engine.seek(to: loaded.duration / 2)
            try check(sought.state == .paused && abs(sought.position - loaded.duration / 2) < 0.01, sample.id + " paused seek")
            _ = try await engine.play()
            try await progress(engine, beyond: sought.position, stage: sample.id + " resumed progress")
            _ = try await engine.seek(to: max(0, duration - 0.15))
            let deadline = ContinuousClock.now + .seconds(5)
            var end = await engine.snapshot()
            while end.state == .playing && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20)); end = await engine.snapshot()
            }
            try check(end.state == .ended && end.completedNaturally, sample.id + " natural end")
            let stopped = await engine.stop()
            try check(stopped.state == .stopped && stopped.position == 0, sample.id + " stop")
            records.append(["id": sample.id, "origin": sample.origin, "format": format.format.rawValue,
                            "codec": format.codec, "sample_rate": format.sampleRate, "channels": format.channels,
                            "bits": format.bits, "duration": duration, "decoded_frames": frames,
                            "tagged": tags.title != nil, "artwork": tags.artwork != nil,
                            "metadata_warning": tags.hasReadWarning, "controls_and_natural_end": true])
            print("PASS \(sample.id): \(String(format: "%.2f", duration))s, full decode, pause/seek/resume/stop/end")
        }
        _ = await engine.unload()
        report["samples"] = records
        let root = try samples.first.map { $0.url.deletingLastPathComponent() }.unwrap()
        let storage = URL(fileURLWithPath: CommandLine.arguments[2]).deletingLastPathComponent().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let indexURL = storage.appending(path: "library.sqlite")
        let index = SQLiteLibraryIndex(fileURL: indexURL)
        let access = DirectAccess()
        let service = MusicLibraryService(index: index, access: access,
            metadata: TrackMetadataService(files: PlaybackFileAccess(access: access)), legacy: NoLegacy())
        let first = try await service.perform(.add([root]), progress: nil, changed: nil)
        try check(first.snapshot.tracks.count == samples.count && first.issues.isEmpty, "mixed library import")
        let warnings = first.snapshot.metadata.values.filter(\.hasReadWarning).count
        let update = try await service.perform(.update(nil), progress: nil, changed: nil)
        try check(update.report?.readCount == warnings && update.report?.reused == samples.count - warnings, "incremental warning-only retry")
        let reopened = try await SQLiteLibraryIndex(fileURL: indexURL).librarySnapshot()
        try check(reopened == update.snapshot, "fresh index restore")
        guard let artist = reopened.metadata.values.compactMap(\.artist).first else { throw Failure(stage: "no search artist") }
        let matches = try await index.searchLibrary(artist, revision: reopened.revision)
        try check(matches.count == reopened.metadata.values.filter { $0.artist == artist }.count, "mixed artist search")
        let ordered = try samples.filter(\.positive).map { sample in
            try reopened.tracks.first { $0.relativePath == sample.url.lastPathComponent }.unwrap()
        }
        var lists = try await index.editPlaylist(.create(id: "acceptance", name: "验收列表"))
        lists = try await index.editPlaylist(.insert(id: "acceptance", revision: lists[0].revision,
            items: ordered.reversed().map { PlaylistItem.capture($0, in: reopened) }, at: nil))
        let restoredLists = try await SQLiteLibraryIndex(fileURL: indexURL).loadPlaylists()
        try check(lists == restoredLists, "playlist order restore")
        report["library"] = ["tracks": samples.count, "warnings_retried": warnings,
                             "unchanged_reused": samples.count - warnings, "search_matches": matches.count,
                             "fresh_restore_and_playlist_order": true]
        if CommandLine.arguments.count == 4 {
            try check(CommandLine.arguments[3] == "--soak", "unknown option")
            let selected = try ["mp3VBR", "alac"].map { kind in try samples.first { $0.kind == kind && $0.positive }.unwrap() }
            let tracks = try selected.map { sample in try reopened.tracks.first { $0.relativePath == sample.url.lastPathComponent }.unwrap() }
            let model = PlaybackModel(engine: engine, files: PlaybackFileAccess(access: access), initialVolume: PlaybackVolume(isMuted: true))
            model.play(tracks[0], in: tracks, bookmarks: reopened.playbackBookmarks)
            let start = ContinuousClock.now
            var seen: Set<String> = [], last: String?
            let durations = records.compactMap { $0["duration"] as? Double }
            let deadline = start + .seconds((durations.max() ?? 600) * 2 + 30)
            while ContinuousClock.now < deadline {
                if let current = model.selectedTrack, !model.isLoading, current.id != last {
                    seen.insert(current.id); last = current.id
                    print("SOAK: now playing \(seen.count)/2")
                }
                try check(model.errorMessage == nil, "continuous playback failure")
                if model.snapshot.state == .ended { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            try check(seen.count == 2 && model.snapshot.state == .ended && model.snapshot.completedNaturally, "continuous natural transition")
            let elapsed = start.duration(to: .now).components
            report["continuous"] = ["queue_items": 2, "elapsed_seconds": Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18,
                                    "formats": ["MP3 VBR", "M4A ALAC"], "natural_end": true]
            model.reset()
        }
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
        print("PASS: acceptance report saved")
    }
    static func progress(_ engine: NativeAudioEngine, beyond position: Double, stage: String) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            let snapshot = await engine.snapshot()
            if snapshot.position > position && [.playing, .ended].contains(snapshot.state) { return }
            try check(snapshot.state != .failed, stage)
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(stage: stage + " clock did not advance")
    }
    struct DirectAccess: FolderAccessProviding {
        func createBookmark(for url: URL) throws -> Data { Data(url.path.utf8) }
        func resolveBookmark(_ data: Data) throws -> ResolvedFolder {
            guard let path = String(data: data, encoding: .utf8) else { throw Failure(stage: "invalid developer reference") }
            return ResolvedFolder(url: URL(fileURLWithPath: path), isStale: false)
        }
        func startAccess(to url: URL) -> Bool { true }
        func stopAccess(to url: URL) {}
    }
    struct NoLegacy: FolderBookmarkStoring {
        func load() throws -> Data? { nil }
        func save(_ data: Data) throws { throw Failure(stage: "unexpected legacy write") }
    }
}
private extension Optional {
    func unwrap() throws -> Wrapped {
        guard let self else { throw AcceptanceProbe.Failure(stage: "required acceptance sample missing") }
        return self
    }
}
