import AVFoundation
import Foundation
import SQLite3

/// Developer-only acceptance probe compiled with the application sources.
/// Source index is opened read-only and backed up before using the repository.
/// Audio uses a direct-file lease: this does NOT verify sandbox authorization.
@main
@MainActor
struct StabilityProbe {
    struct Failure: Error { let stage: String }
    static func check(_ value: Bool, _ stage: String) throws { if !value { throw Failure(stage: stage) } }
    static func ms(_ start: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: .now).components
        return Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
    }
    static func summary(_ values: [Double]) -> [String: Double] {
        let sorted = values.sorted()
        return ["count": Double(sorted.count), "median_ms": sorted[sorted.count / 2],
                "p95_ms": sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))], "max_ms": sorted.last!]
    }
    static func main() async {
        do { try await run() }
        catch { print("FAIL: \((error as? Failure)?.stage ?? "probe operation (details intentionally omitted)")"); exit(1) }
    }
    static func run() async throws {
        guard CommandLine.arguments.count == 3 || (CommandLine.arguments.count == 4 && CommandLine.arguments[3] == "--soak") else { throw Failure(stage: "usage: stability-probe SOURCE_INDEX SCRATCH_DIRECTORY [--soak]") }
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let root = URL(fileURLWithPath: CommandLine.arguments[2]).appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let copy = root.appending(path: "snapshot.sqlite")
        try backup(source, to: copy)
        let index = SQLiteLibraryIndex(fileURL: copy)
        var report: [String: Any] = ["scope": "warm local probe; direct file access; no sandbox or real 10000-song claim"]
        var times: [Double] = []
        for _ in 0..<5 { let start = ContinuousClock.now; _ = try await index.librarySnapshot(); times.append(ms(start)) }
        report["index_load"] = summary(times)
        let library = try await index.librarySnapshot()
        try check(!library.tracks.isEmpty, "empty fixture library")
        report["real_tracks"] = library.tracks.count
        var search: [String: Any] = [:]
        for (label, query) in [("chinese", "爱"), ("initials", "hs"), ("pinyin", "zhoujielun"), ("missing", "no-match-98371")] {
            times = []; var count = 0
            for _ in 0..<5 { let start = ContinuousClock.now; count = try await index.searchLibrary(query, revision: library.revision).count; times.append(ms(start)) }
            search[label] = ["timing": summary(times), "matches": count]
        }
        report["search_sql_only"] = search
        var data: [String: Any] = [:]
        for count in [library.tracks.count, 10_000] {
            var fixture = library
            if count != library.tracks.count {
                fixture.tracks = []; fixture.metadata = [:]; fixture.excludedIDs = []
                for n in 0..<count {
                    let original = library.tracks[n % library.tracks.count]
                    let track = LibraryTrack(relativePath: "synthetic/\(n).flac", sourceID: original.sourceID)
                    fixture.tracks.append(track); fixture.metadata[track.id] = library.metadata[original.id]
                }
            }
            var rows: [LibraryTableRow] = []; times = []
            for _ in 0..<5 { let start = ContinuousClock.now; rows = LibraryTableData.rows(fixture.tracks.reversed(), in: fixture, order: [LibraryTableData.titleOrder]); times.append(ms(start)) }
            var result: [String: Any] = ["row_sort": summary(times)]
            let rowModel = LibraryRowsModel()
            let dispatch = ContinuousClock.now
            rowModel.update(fixture.tracks.reversed(), in: fixture, order: [LibraryTableData.titleOrder])
            result["background_submit_ms"] = ms(dispatch)
            var heartbeats = 0, largestGap = 0.0
            while rowModel.isPreparing {
                let tick = ContinuousClock.now
                try await Task.sleep(for: .milliseconds(5))
                largestGap = max(largestGap, ms(tick)); heartbeats += 1
            }
            try check(rowModel.rows == rows, "background sort identity/order")
            result["background_main_actor_heartbeats"] = heartbeats
            result["background_max_heartbeat_gap_ms"] = largestGap
            times = []; var payloadBytes = 0
            for _ in 0..<5 {
                let start = ContinuousClock.now
                let payload = try LibraryQueueDrag(revision: fixture.revision, ids: rows.map(\.id)).encoded()
                let decoded = try LibraryQueueDrag.decode(payload)
                try check(decoded.tracks(in: fixture)?.count == count, "drag payload roundtrip")
                times.append(ms(start)); payloadBytes = payload.count
            }
            result["single_drag_payload_encode_decode_resolve"] = summary(times)
            result["drag_payload_bytes"] = payloadBytes

            try check(Set(rows.map(\.id)).count == count, "sorted identity loss")
            let playlist = SavedPlaylist(id: "probe", name: "Probe", revision: "1", items: fixture.tracks.map { PlaylistItem.capture($0, in: fixture) })
            times = []
            for _ in 0..<5 { let start = ContinuousClock.now; let resolved = PlaylistRow.rows(playlist, in: fixture); times.append(ms(start)); try check(resolved.count == count, "playlist identity loss") }
            result["playlist_resolve"] = summary(times)
            let session = PlaybackSession(tracks: fixture.tracks, currentID: fixture.tracks[0].id, position: 37, duration: 120)
            let store = PlaybackSessionStore(url: root.appending(path: "session-\(count).json")); times = []
            for _ in 0..<5 { let start = ContinuousClock.now; try await store.save(session); let loaded = try await store.load(); times.append(ms(start)); try check(loaded == session, "session roundtrip") }
            result["session_write_and_read"] = summary(times)
            data[String(count)] = result
        }
        report["data_operations"] = data

        let direct = DirectFolderAccess()
        let importedIndex = SQLiteLibraryIndex(fileURL: root.appending(path: "incremental.sqlite"))
        let service = MusicLibraryService(index: importedIndex, access: direct,
            metadata: TrackMetadataService(files: PlaybackFileAccess(access: direct)), legacy: EmptyProbeLegacy())
        let importStart = ContinuousClock.now
        let imported = try await service.perform(.add(library.folders.map { URL(fileURLWithPath: $0.location) }), progress: nil, changed: nil)
        try check(imported.issues.isEmpty && imported.snapshot.tracks.count == library.tracks.count, "real initial import")
        let initialImportMS = ms(importStart), updateStart = ContinuousClock.now
        let updated = try await service.perform(.update(nil), progress: nil, changed: nil)
        try check(updated.report?.readCount == 0 && updated.report?.reused == library.tracks.count, "real unchanged rescan must reuse metadata")
        report["real_incremental_scan"] = ["initial_import_ms": initialImportMS, "unchanged_ms": ms(updateStart),
            "metadata_reads": updated.report!.readCount, "reused": updated.report!.reused]
        let lyricsService = LocalLyricsService(store: LyricsSettingsStore(url: root.appending(path: "lyrics.json")), access: direct)
        let lyricsModel = LyricsModel(service: lyricsService)
        let finalTrack = library.tracks[min(29, library.tracks.count - 1)]
        for track in library.tracks.prefix(30) {
            let tags = library.metadata[track.id] ?? TrackMetadata()
            let folder = library.folders.first { $0.id == track.sourceID }!
            lyricsModel.configure(LyricsRequest(track: track, title: tags.displayTitle(for: track), artist: tags.artist,
                                               musicBookmark: Data(folder.location.utf8)))
            await Task.yield()
        }
        let lyricsEnd = ContinuousClock.now + .seconds(8)
        while lyricsModel.isLoading && ContinuousClock.now < lyricsEnd { try await Task.sleep(for: .milliseconds(5)) }
        try check(!lyricsModel.isLoading && lyricsModel.request?.track == finalTrack, "latest real lyrics request")
        let expectedLyrics = try await lyricsService.load(lyricsModel.request)
        try check(lyricsModel.result == expectedLyrics, "late lyrics cannot overwrite last track")
        report["rapid_real_lyrics_changes"] = ["requests": min(30, library.tracks.count), "last_has_document": expectedLyrics.document != nil]

        let access = ProbeAccess(), engine = NativeAudioEngine(volume: 0)
        let roots = Dictionary(uniqueKeysWithValues: library.folders.map { ($0.id, URL(fileURLWithPath: $0.location)) })
        var urls: [URL] = [], durations: [Double] = [], formats: Set<String> = [], prepareTimes: [Double] = [], maxFrames: Int64 = 0
        for track in library.tracks {
            guard let root = track.sourceID.flatMap({ roots[$0] }) else { throw Failure(stage: "missing source") }
            let url = root.appending(path: track.relativePath); urls.append(url)
            let header = try AVAudioFile(forReading: url)
            formats.insert("\(Int(header.processingFormat.sampleRate))Hz/\(header.processingFormat.channelCount)ch")
            access.begin()
            let start = ContinuousClock.now
            let loaded = try await engine.load(ScopedAudioFile(url: url, root: root, access: access))
            prepareTimes.append(ms(start)); durations.append(loaded.duration)
            let frames = await engine.decodedFrameCount; maxFrames = max(maxFrames, frames)
            try check(loaded.duration > 0 && loaded.state == .stopped, "real FLAC prepare")
            try check(frames <= Int64(PCMFileReader.bufferFrames) * Int64(NativeAudioEngine.maximumQueuedBuffers), "unbounded pre-read")
            _ = await engine.stop()
        }
        report["real_flac_prepare"] = ["timing": summary(prepareTimes), "formats": formats.sorted(), "max_decoded_frames": maxFrames]
        let selected = Array(Set([0, 1, 2, urls.count / 2, urls.count - 2, urls.count - 1])).sorted().filter { urls.indices.contains($0) }
        var startTimes: [Double] = []
        for n in selected {
            let url = urls[n]; access.begin()
            let start = ContinuousClock.now
            let loaded = try await engine.load(ScopedAudioFile(url: url, root: url.deletingLastPathComponent(), access: access))
            _ = try await engine.play(); startTimes.append(ms(start))
            try await Task.sleep(for: .milliseconds(100))
            let playing = await engine.snapshot(); try check(playing.state == .playing && playing.position > 0, "real playback clock")
            let paused = await engine.pause(); try await Task.sleep(for: .milliseconds(70))
            let frozen = await engine.snapshot(); try check(abs(paused.position - frozen.position) < 0.02, "pause clock")
            for step in 1...12 { _ = try await engine.seek(to: loaded.duration * Double(step % 10) / 10) }
            let sought = try await engine.seek(to: loaded.duration / 2)
            try check(sought.state == .paused && abs(sought.position - loaded.duration / 2) < 0.02, "paused repeated seek")
            _ = try await engine.play(); try await Task.sleep(for: .milliseconds(80))
            let continued = await engine.snapshot(); try check(continued.position > sought.position, "seek resume")
            _ = try await engine.seek(to: max(0, loaded.duration - 0.08))
            let end = ContinuousClock.now + .seconds(3)
            var ended = await engine.snapshot()
            while ended.state == .playing && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)); ended = await engine.snapshot() }
            try check(ended.state == .ended && ended.completedNaturally, "real natural end")
            _ = await engine.stop()
        }
        report["real_play_pause_seek_end"] = ["files": selected.count, "start_timing": summary(startTimes)]
        let files = ProbeFiles(roots: roots, access: access)
        let model = PlaybackModel(engine: engine, files: files, initialVolume: PlaybackVolume(isMuted: true))
        let bookmarks = library.playbackBookmarks
        let tracks = library.tracks
        for n in 0..<30 {
            model.play(tracks[n % tracks.count], in: tracks, bookmarks: bookmarks)
            if n % 3 == 0 { try await Task.sleep(for: .milliseconds(4)) }
        }
        try await settle(model)
        try check(model.selectedTrack == tracks[29 % tracks.count] && model.snapshot.state == .playing && model.errorMessage == nil, "rapid real track changes")
        model.togglePlayback(); try await settle(model)
        model.seek(to: min(37, model.snapshot.duration / 2)); try await settle(model)
        let final = await model.checkpointForTermination()
        model.reset(); try await settle(model)
        try check(model.restoreSession(final, in: library), "native session restore")
        try check(model.snapshot.state == .paused && model.snapshot.position == final.position, "native restored paused")
        model.togglePlayback(); try await settle(model)
        try check(model.snapshot.state == .playing && model.snapshot.position >= final.position, "native resumed position")
        model.reset(); try await settle(model)
        try check(access.active == 0, "leaked direct-file leases")
        if CommandLine.arguments.count == 4 {
            let indices = durations.indices.sorted { durations[$0] < durations[$1] }.prefix(2)
            let continuous = indices.map { tracks[$0] }
            let total = indices.reduce(0.0) { $0 + durations[$1] }
            FileHandle.standardOutput.write(Data("SOAK: two complete real FLAC files, expected seconds=\(Int(total)), no seeks, muted\n".utf8))
            model.play(continuous[0], in: continuous, bookmarks: bookmarks)
            try await settle(model)
            var seen = [model.selectedTrack!.id], maximumQueued = 0
            let deadline = ContinuousClock.now + .seconds(total + 20)
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                try check(model.errorMessage == nil && model.snapshot.state != .failed, "full-file continuous playback failed")
                if let id = model.selectedTrack?.id, seen.last != id { seen.append(id) }
                maximumQueued = max(maximumQueued, await engine.queuedBufferCount)
                if model.snapshot.state == .ended && model.selectedTrack == continuous.last { break }
            }
            try check(model.snapshot.state == .ended && model.snapshot.completedNaturally && seen == continuous.map(\.id), "full-file queue completion")
            try check(maximumQueued <= NativeAudioEngine.maximumQueuedBuffers, "full-file buffer bound")
            report["full_file_continuous_playback"] = ["tracks": continuous.count, "audio_seconds": total, "max_queued_buffers": maximumQueued]
            model.reset(); try await settle(model)
            try check(access.active == 0, "full-file leases leaked")
        }
        try await verifyFailures(root: root, original: urls[0], library: library, files: files)
        report["isolated_real_file_and_store_failures"] = "PASS"
        report["rapid_native_changes"] = 30
        report["lease_balance"] = access.active
        report["result"] = "PASS"
        let encoded = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try encoded.write(to: root.appending(path: "report.json"), options: .atomic)
        print(String(decoding: encoded, as: UTF8.self))
    }
    private static func verifyFailures(root: URL, original: URL, library: MusicLibrarySnapshot, files: ProbeFiles) async throws {
        let samples = root.appending(path: "samples")
        try FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
        let valid = samples.appending(path: "valid.flac"), moved = samples.appending(path: "moved.flac")
        try FileManager.default.copyItem(at: original, to: valid)
        let direct = DirectFolderAccess(), provider = PlaybackFileAccess(access: direct)
        let bookmark = Data(samples.path.utf8), track = LibraryTrack(relativePath: "valid.flac")
        try FileManager.default.moveItem(at: valid, to: moved)
        do { _ = try await provider.open(track, bookmark: bookmark); throw Failure(stage: "missing file accepted") }
        catch let failure as Failure { throw failure }
        catch { try check(error as? PlaybackError == .fileUnavailable, "missing file error") }
        do { _ = try await provider.open(track, bookmark: Data([255])); throw Failure(stage: "invalid grant accepted") }
        catch let failure as Failure { throw failure }
        catch { try check(error as? PlaybackError == .accessDenied, "invalid grant error") }
        try FileManager.default.moveItem(at: moved, to: valid)
        let corrupt = samples.appending(path: "corrupt.flac")
        try FileManager.default.copyItem(at: valid, to: corrupt)
        let handle = try FileHandle(forWritingTo: corrupt); try handle.truncate(atOffset: 128); try handle.close()
        let engine = NativeAudioEngine(volume: 0)
        do {
            let file = try await provider.open(LibraryTrack(relativePath: "corrupt.flac"), bookmark: bookmark)
            _ = try await engine.load(file); throw Failure(stage: "truncated FLAC accepted")
        } catch let failure as Failure { throw failure }
        catch { try check(error as? PlaybackError == .cannotDecode, "truncated FLAC error") }
        let restored = try await engine.load(provider.open(track, bookmark: bookmark))
        try check(restored.duration > 0, "valid file after decode failure")
        _ = try await engine.play(); _ = await engine.stop()

        let blocked = root.appending(path: "blocked")
        let marker = Data("preserve existing file".utf8); try marker.write(to: blocked)
        let model = PlaybackModel(engine: NativeAudioEngine(volume: 0), files: files, initialVolume: PlaybackVolume(isMuted: true))
        let controller = PlaybackSessionController(model: model, store: PlaybackSessionStore(url: blocked.appending(path: "session.json")))
        controller.restoreIfNeeded { library }
        let ready = ContinuousClock.now + .seconds(4)
        while !controller.isReady && ContinuousClock.now < ready { try await Task.sleep(for: .milliseconds(5)) }
        try check(controller.isReady, "failed-store restoration readiness")
        model.play(library.tracks[0], in: library.tracks, bookmarks: library.playbackBookmarks)
        try await settle(model)
        let deadline = ContinuousClock.now + .seconds(4)
        while controller.notice == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try check(controller.notice != nil && model.snapshot.state == .playing, "failed write must warn without stopping audio")
        model.reset(); try await settle(model); await controller.flush()
        try check(try Data(contentsOf: blocked) == marker, "failed write damaged existing data")
    }
    static func settle(_ model: PlaybackModel) async throws {
        let end = ContinuousClock.now + .seconds(8)
        while (model.isLoading || model.isCommandRunning) && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        try check(!model.isLoading && !model.isCommandRunning, "model operation timeout")
    }
    static func backup(_ source: URL, to destination: URL) throws {
        var input: OpaquePointer?, output: OpaquePointer?
        defer { sqlite3_close(input); sqlite3_close(output) }
        try check(sqlite3_open_v2(source.path, &input, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, "open read-only source index")
        try check(sqlite3_open(destination.path, &output) == SQLITE_OK, "create scratch index")
        guard let copy = sqlite3_backup_init(output, "main", input, "main") else { throw Failure(stage: "snapshot backup") }
        let status = sqlite3_backup_step(copy, -1); sqlite3_backup_finish(copy)
        try check(status == SQLITE_DONE, "consistent index snapshot")
    }
}

private final class ProbeAccess: FolderAccessProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var active: Int { lock.withLock { count } }
    func begin() { lock.withLock { count += 1 } }
    func createBookmark(for url: URL) throws -> Data { throw StabilityProbe.Failure(stage: "probe cannot create grants") }
    func resolveBookmark(_ data: Data) throws -> ResolvedFolder { throw StabilityProbe.Failure(stage: "probe cannot resolve grants") }
    func startAccess(to url: URL) -> Bool { false }
    func stopAccess(to url: URL) { lock.withLock { count -= 1 } }
}
private struct ProbeFiles: PlaybackFileProviding {
    let roots: [String: URL]
    let access: ProbeAccess
    func open(_ track: LibraryTrack, bookmark: Data) async throws -> ScopedAudioFile {
        try Task.checkCancellation()
        guard let root = track.sourceID.flatMap({ roots[$0] }) else { throw PlaybackError.fileUnavailable }
        access.begin()
        return ScopedAudioFile(url: root.appending(path: track.relativePath), root: root, access: access)
    }
}


/// Probe-only path-based access. Never used by the sandbox app or committed data.
private struct DirectFolderAccess: FolderAccessProviding {
    func createBookmark(for url: URL) throws -> Data { Data(url.path.utf8) }
    func resolveBookmark(_ data: Data) throws -> ResolvedFolder {
        guard let path = String(data: data, encoding: .utf8), path.hasPrefix("/") else { throw LibraryFolderError.authorizationInvalid }
        return ResolvedFolder(url: URL(fileURLWithPath: path), isStale: false)
    }
    func startAccess(to url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    func stopAccess(to url: URL) {}
}
private struct EmptyProbeLegacy: FolderBookmarkStoring {
    func load() throws -> Data? { nil }
    func save(_ data: Data) throws { throw StabilityProbe.Failure(stage: "unexpected legacy write") }
}
