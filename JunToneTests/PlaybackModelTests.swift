import XCTest
@testable import JunTone

@MainActor
final class PlaybackModelTests: XCTestCase {
    private let tracks = ["one.flac", "two.flac", "three.flac"].map { LibraryTrack(relativePath: $0) }

    func testRepeatOneNaturalCompletionReplaysButManualNextChangesTrack() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.mode = .repeatOne
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        for count in 2...3 {
            await engine.complete()
            try await waitForPlays(engine, count)
            try await settle(model)
            XCTAssertEqual(model.selectedTrack, tracks[0])
            XCTAssertEqual(model.snapshot.state, .playing)
        }
        model.next()
        try await settle(model)
        XCTAssertEqual(model.selectedTrack, tracks[1])
        model.reset()
        try await settle(model)
        XCTAssertEqual(model.mode, .repeatOne)
    }

    func testListLoopWrapsAtEndAndLiveSwitchToSequentialStopsAtEnd() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.mode = .repeatAll
        model.play(tracks[2], in: tracks, bookmark: Data())
        try await settle(model)
        await engine.complete()
        try await waitUntil { model.selectedTrack == self.tracks[0] && !model.isLoading }
        model.previous()
        try await settle(model)
        XCTAssertEqual(model.selectedTrack, tracks[2])
        model.mode = .sequential
        XCTAssertEqual(model.snapshot.state, .playing)
        await engine.complete()
        try await waitUntil { model.snapshot.state == .ended }
        XCTAssertEqual(model.selectedTrack, tracks[2])
        XCTAssertFalse(model.canPlayNext)
        model.reset()
        try await settle(model)
    }

    func testRandomCompletionAndHistoryDoNotReorderQueue() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.mode = .shuffle
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        await engine.complete()
        try await waitUntil { model.selectedTrack != self.tracks[0] && !model.isLoading }
        let randomlySelected = model.selectedTrack
        model.previous()
        try await settle(model)
        XCTAssertEqual(model.selectedTrack, tracks[0])
        model.next()
        try await settle(model)
        XCTAssertEqual(model.selectedTrack, randomlySelected)
        XCTAssertEqual(model.queue.tracks, tracks)
        model.reset()
        try await settle(model)
    }

    func testSwitchingAllModesDoesNotResumePausedPlaybackOrChangePosition() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(tracks[1], in: tracks, bookmark: Data())
        try await settle(model)
        model.togglePlayback()
        try await settle(model)
        model.seek(to: 40)
        try await settle(model)
        for mode in PlaybackMode.allCases {
            model.mode = mode
            XCTAssertEqual(model.selectedTrack, tracks[1])
            XCTAssertEqual(model.snapshot.state, .paused)
            XCTAssertEqual(model.snapshot.position, 40)
        }
        let plays = await engine.plays
        XCTAssertEqual(plays, 1)
        model.stop()
        try await settle(model)
        model.mode = .repeatOne
        XCTAssertEqual(model.snapshot.state, .stopped)
        model.reset()
        try await settle(model)
    }

    func testSeekingToEndDoesNotTriggerAnyPlaybackMode() async throws {
        for mode in PlaybackMode.allCases {
            let engine = ModelTestEngine()
            let model = PlaybackModel(engine: engine, files: ModelTestFiles())
            model.mode = mode
            model.play(tracks[0], in: tracks, bookmark: Data())
            try await settle(model)
            model.seek(to: 120)
            try await settle(model)
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertEqual(model.snapshot.state, .ended)
            XCTAssertEqual(model.selectedTrack, tracks[0])
            let plays = await engine.plays
            XCTAssertEqual(plays, 1)
            model.reset()
            try await settle(model)
        }
    }

    func testLoopingAndRandomModesDoNotRetryFailedFilesAutomatically() async throws {
        for mode in [PlaybackMode.shuffle, .repeatOne, .repeatAll] {
            let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles(failedPath: "one.flac"))
            model.mode = mode
            model.play(tracks[0], in: tracks, bookmark: Data())
            try await settle(model)
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertEqual(model.snapshot.state, .failed)
            XCTAssertEqual(model.selectedTrack, tracks[0])
            model.next()
            try await settle(model)
            XCTAssertEqual(model.snapshot.state, .playing)
            XCTAssertNotEqual(model.selectedTrack, tracks[0])
            model.reset()
            try await settle(model)
        }
    }

    func testModePreferenceRestoresWithoutQueueAndUnknownValuesFallBack() async throws {
        let suite = "JunToneTests.Modes.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = PlaybackModePreferences(defaults: defaults)
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles(), preferences: preferences)
        XCTAssertEqual(model.mode, .sequential)
        model.mode = .shuffle
        let reopened = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles(), preferences: preferences)
        XCTAssertEqual(reopened.mode, .shuffle)
        XCTAssertNil(reopened.selectedTrack)
        XCTAssertEqual(reopened.snapshot.state, .idle)
        defaults.set("future-mode", forKey: "playback.mode")
        XCTAssertEqual(preferences.mode, .sequential)
    }

    func testNavigationUsesFullQueueAndStopReplayKeepsIt() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        // The UI passes the full library even when the clicked track came from search.
        model.play(tracks[1], in: tracks, bookmark: Data([1]))
        try await settle(model)
        XCTAssertEqual(model.queue.tracks, tracks)
        model.next()
        try await settle(model)
        XCTAssertEqual(model.selectedTrack, tracks[2])
        XCTAssertFalse(model.canPlayNext)
        model.next()
        XCTAssertEqual(model.selectedTrack, tracks[2])
        model.previous()
        try await settle(model)
        XCTAssertEqual(model.selectedTrack, tracks[1])
        model.stop()
        try await settle(model)
        model.togglePlayback()
        try await settle(model)
        XCTAssertEqual(model.queue.index, 1)
        XCTAssertTrue(model.canPlayNext)
        model.reset()
        try await settle(model)
        XCTAssertTrue(model.queue.tracks.isEmpty)
        XCTAssertFalse(model.canPlayNext)
        XCTAssertFalse(model.canPlayPrevious)
    }

    func testNaturalCompletionAdvancesExactlyOnceAndQueueEndCanReplay() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(tracks[1], in: tracks, bookmark: Data())
        try await settle(model)
        await engine.complete()
        try await waitUntil { model.selectedTrack == self.tracks[2] && !model.isLoading }
        XCTAssertEqual(model.snapshot.state, .playing)
        await engine.complete()
        try await waitUntil { model.snapshot.state == .ended }
        XCTAssertEqual(model.selectedTrack, tracks[2])
        let plays = await engine.plays
        XCTAssertEqual(plays, 2)
        model.togglePlayback()
        try await settle(model)
        await engine.complete()
        try await waitUntil { model.snapshot.state == .ended }
        XCTAssertEqual(model.selectedTrack, tracks[2])
        model.reset()
        try await settle(model)
    }

    func testManualSeekToEndAndPauseDoNotAdvance() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        model.togglePlayback()
        try await settle(model)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(model.snapshot.state, .paused)
        XCTAssertEqual(model.selectedTrack, tracks[0])
        model.seek(to: 120)
        try await settle(model)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(model.snapshot.state, .ended)
        XCTAssertEqual(model.selectedTrack, tracks[0])
        model.togglePlayback()
        try await settle(model)
        await engine.complete()
        try await waitUntil { model.selectedTrack == self.tracks[1] && !model.isLoading }
        model.reset()
        try await settle(model)
    }

    func testFailedNextTrackStopsAndAllowsManualRecovery() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles(failedPath: "two.flac"))
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        await engine.complete()
        try await waitUntil { model.snapshot.state == .failed }
        XCTAssertEqual(model.selectedTrack, tracks[1])
        XCTAssertEqual(model.errorMessage, PlaybackError.fileUnavailable.localizedDescription)
        XCTAssertTrue(model.canPlayNext)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(model.selectedTrack, tracks[1])
        model.next()
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing)
        XCTAssertEqual(model.selectedTrack, tracks[2])
        XCTAssertNil(model.errorMessage)
        model.reset()
        try await settle(model)
    }

    func testDecodeFailureDoesNotAutomaticallySkip() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        await engine.fail()
        try await waitUntil { model.snapshot.state == .failed }
        XCTAssertEqual(model.selectedTrack, tracks[0])
        XCTAssertNotNil(model.errorMessage)
        model.next()
        try await settle(model)
        XCTAssertEqual(model.selectedTrack, tracks[1])
        XCTAssertEqual(model.snapshot.state, .playing)
        model.reset()
        try await settle(model)
    }

    func testOldCompletionCannotSkipTrackAfterManualNext() async throws {
        let engine = ModelTestEngine()
        await engine.delayCompletionSnapshot()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        await engine.waitForSnapshot()
        model.next()
        try await settle(model)
        await engine.releaseSnapshot()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(model.selectedTrack, tracks[1])
        let plays = await engine.plays
        XCTAssertEqual(plays, 2)
        model.reset()
        try await settle(model)
    }

    func testRapidNavigationCancelsOldLoadAndStopPreventsAutoplay() async throws {
        let engine = ModelTestEngine(delayLoad: true)
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        await engine.waitForLoad()
        model.next()
        model.next()
        try await settle(model)
        await engine.finishLoad()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(model.selectedTrack, tracks[2])
        let plays = await engine.plays
        XCTAssertEqual(plays, 1)
        model.stop()
        try await settle(model)
        await engine.complete()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(model.snapshot.state, .stopped)
        XCTAssertEqual(model.selectedTrack, tracks[2])
    }

    func testPauseSeekResumeStopAndReplay() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(LibraryTrack(relativePath: "one.flac"), bookmark: Data())
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing)
        model.togglePlayback()
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .paused)
        model.seek(to: 40)
        try await settle(model)
        XCTAssertEqual(model.snapshot.position, 40)
        XCTAssertEqual(model.snapshot.state, .paused)
        model.togglePlayback()
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing)
        model.stop()
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .stopped)
        XCTAssertEqual(model.snapshot.position, 0)
        XCTAssertFalse(model.canSeek)
        model.togglePlayback()
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing)
        model.reset()
        try await settle(model)
        XCTAssertNil(model.selectedTrack)
    }

    func testPauseAndResumeKeepProgressVisibleWhileCommandsAreBusy() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        model.play(LibraryTrack(relativePath: "one.flac"), bookmark: Data())
        try await settle(model)
        model.togglePlayback()
        XCTAssertTrue(model.isCommandRunning)
        XCTAssertTrue(model.canShowProgress)
        XCTAssertFalse(model.canSeek)
        try await settle(model)
        model.togglePlayback()
        XCTAssertTrue(model.isCommandRunning)
        XCTAssertTrue(model.canShowProgress)
        XCTAssertFalse(model.canSeek)
        try await settle(model)
        XCTAssertTrue(model.canSeek)
    }

    func testStoppingDuringLoadPreventsLateAutoplay() async throws {
        let engine = ModelTestEngine(delayLoad: true)
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(LibraryTrack(relativePath: "one.flac"), bookmark: Data())
        await engine.waitForLoad()
        model.stop()
        try await settle(model)
        await engine.finishLoad()
        for _ in 0..<20 { await Task.yield() }
        let plays = await engine.plays
        XCTAssertEqual(plays, 0)
        XCTAssertEqual(model.snapshot.state, .stopped)
        XCTAssertFalse(model.isLoading)
    }

    func testAccessFailureShowsErrorAndStopClearsIt() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles(fails: true))
        model.play(LibraryTrack(relativePath: "one.flac"), bookmark: Data())
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .failed)
        XCTAssertEqual(model.errorMessage, PlaybackError.accessDenied.localizedDescription)
        model.stop()
        try await settle(model)
        XCTAssertNil(model.errorMessage)
    }

    func testCrossSourceNavigationUsesTheTargetBookmarkAndSameNamesDoNotCollide() async throws {
        let engine = ModelTestEngine(), recorder = SourceFileRecorder()
        let a = LibraryTrack(relativePath: "same.flac", sourceID: "a")
        let b = LibraryTrack(relativePath: "same.flac", sourceID: "b")
        let model = PlaybackModel(engine: engine, files: SourceModelFiles(recorder: recorder))
        model.play(a, in: [a,b], bookmarks: ["a": Data([1]), "b": Data([2])])
        try await settle(model)
        model.next(); try await settle(model)
        XCTAssertEqual(model.selectedTrack, b)
        model.previous(); try await settle(model)
        await engine.complete()
        try await waitUntil { model.selectedTrack == b && !model.isLoading }
        let opened = await recorder.bookmarks
        XCTAssertEqual(opened, [Data([1]), Data([2]), Data([1]), Data([2])])
        model.reset(); try await settle(model)
    }

    func testRemovingAnUnrelatedSourcePrunesQueueWithoutInterruptingCurrentTrack() async throws {
        let engine = ModelTestEngine(), recorder = SourceFileRecorder()
        let a = LibraryTrack(relativePath: "same.flac", sourceID: "a")
        let b = LibraryTrack(relativePath: "same.flac", sourceID: "b")
        let model = PlaybackModel(engine: engine, files: SourceModelFiles(recorder: recorder))
        model.play(a, in: [a,b], bookmarks: ["a": Data([1]), "b": Data([2])])
        try await settle(model)
        model.togglePlayback(); try await settle(model)
        model.seek(to: 40); try await settle(model)
        model.reconcileSources(["a": Data([1])])
        XCTAssertEqual(model.queue.tracks, [a])
        XCTAssertEqual(model.selectedTrack, a)
        XCTAssertEqual(model.snapshot.state, .paused)
        XCTAssertEqual(model.snapshot.position, 40)
        model.reconcileSources(["a": Data([3])])
        try await settle(model)
        XCTAssertNil(model.selectedTrack)
        XCTAssertEqual(model.snapshot.state, .idle)
    }

    func testRemovingSourceDuringLoadPreventsOldTaskFromStartingPlayback() async throws {
        let engine = ModelTestEngine(delayLoad: true)
        let model = PlaybackModel(engine: engine, files: SourceModelFiles(recorder: SourceFileRecorder()))
        let a = LibraryTrack(relativePath: "one.flac", sourceID: "a")
        model.play(a, in: [a], bookmarks: ["a": Data([1])])
        await engine.waitForLoad()
        model.reconcileSources([:])
        await engine.finishLoad()
        try await settle(model)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertNil(model.selectedTrack)
        let plays = await engine.plays
        XCTAssertEqual(plays, 0)
    }

    func testUnavailableSourcesAreExcludedWhenCreatingPlaybackQueue() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: SourceModelFiles(recorder: SourceFileRecorder()))
        let a = LibraryTrack(relativePath: "same.flac", sourceID: "a")
        let b = LibraryTrack(relativePath: "same.flac", sourceID: "b")
        model.play(a, in: [a,b], bookmarks: ["a": Data([1])])
        try await settle(model)
        XCTAssertEqual(model.queue.tracks, [a])
        XCTAssertFalse(model.canPlayNext)
        model.next()
        XCTAssertEqual(model.selectedTrack, a)
        model.reset(); try await settle(model)
    }

    func testExcludingOtherQueueItemsPreservesPlaybackAndCurrentExclusionStops() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data([1]))
        try await settle(model)
        model.togglePlayback(); try await settle(model)
        model.seek(to: 30); try await settle(model)
        model.excludeTracks([tracks[1].id])
        XCTAssertEqual(model.selectedTrack, tracks[0])
        XCTAssertEqual(model.snapshot.state, .paused)
        XCTAssertEqual(model.snapshot.position, 30)
        XCTAssertFalse(model.queue.tracks.contains(tracks[1]))
        model.excludeTracks([tracks[0].id])
        try await settle(model)
        XCTAssertNil(model.selectedTrack)
        XCTAssertEqual(model.snapshot.state, .idle)
    }

    func testExcludingCurrentTrackDuringLoadPreventsLatePlayback() async throws {
        let engine = ModelTestEngine(delayLoad: true)
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(tracks[0], bookmark: Data([1]))
        await engine.waitForLoad()
        model.excludeTracks([tracks[0].id])
        await engine.finishLoad()
        try await settle(model)
        for _ in 0..<10 { await Task.yield() }
        let plays = await engine.plays
        XCTAssertEqual(plays, 0)
        XCTAssertNil(model.selectedTrack)
    }

    func testReorderingPlayingAndPausedQueuesDoesNotRestartAudioOrSeek() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        model.seek(to: 37); try await settle(model)
        let context = model.queueID
        XCTAssertTrue(model.moveQueue(fromOffsets: [2], toOffset: 1, expectedIDs: tracks.map(\.id), queueID: context))
        XCTAssertEqual(model.snapshot.state, .playing)
        XCTAssertEqual(model.snapshot.position, 37)
        model.togglePlayback(); try await settle(model)
        XCTAssertTrue(model.moveQueue(fromOffsets: [0], toOffset: 3, expectedIDs: model.queue.tracks.map(\.id), queueID: context))
        XCTAssertEqual(model.selectedTrack, tracks[0])
        XCTAssertEqual(model.snapshot.state, .paused)
        XCTAssertEqual(model.snapshot.position, 37)
        XCTAssertEqual(model.queueID, context)
        let plays = await engine.plays
        XCTAssertEqual(plays, 1)
        model.reset(); try await settle(model)
    }

    func testNaturalCompletionUsesManuallyReorderedNextTrack() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        XCTAssertTrue(model.moveQueue(fromOffsets: [2], toOffset: 1, expectedIDs: tracks.map(\.id), queueID: model.queueID))
        await engine.complete()
        try await waitUntil { model.selectedTrack == self.tracks[2] && !model.isLoading }
        XCTAssertEqual(model.snapshot.state, .playing)
        model.reset(); try await settle(model)
    }

    func testStaleMoveCannotModifyAReorderedOrReplacedQueue() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        let originalID = model.queueID, ids = tracks.map(\.id)
        XCTAssertTrue(model.moveQueue(fromOffsets: [2], toOffset: 1, expectedIDs: ids, queueID: originalID))
        let moved = model.queue
        XCTAssertFalse(model.moveQueue(fromOffsets: [1], toOffset: 0, expectedIDs: ids, queueID: originalID))
        XCTAssertEqual(model.queue, moved)
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        XCTAssertFalse(model.moveQueue(fromOffsets: [2], toOffset: 1, expectedIDs: ids, queueID: originalID))
        XCTAssertEqual(model.queue.tracks, tracks)
        model.reset(); try await settle(model)
    }

    func testMovingDuringLoadKeepsTheOriginalFileAndReanchorsNext() async throws {
        let engine = ModelTestEngine(delayLoad: true)
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(tracks[1], in: tracks, bookmark: Data())
        await engine.waitForLoad()
        XCTAssertTrue(model.moveQueue(fromOffsets: [1], toOffset: 0, expectedIDs: tracks.map(\.id), queueID: model.queueID))
        XCTAssertTrue(model.isLoading)
        await engine.finishLoad()
        try await settle(model)
        XCTAssertEqual(model.selectedTrack, tracks[1])
        XCTAssertEqual(model.snapshot.state, .playing)
        model.next(); try await settle(model)
        XCTAssertEqual(model.selectedTrack, tracks[0])
        model.reset(); try await settle(model)
    }

    func testSelectingQueuedTrackRetainsEditedOrderAndUsesTargetSource() async throws {
        let recorder = SourceFileRecorder()
        let model = PlaybackModel(engine: ModelTestEngine(), files: SourceModelFiles(recorder: recorder))
        let a = LibraryTrack(relativePath: "same.flac", sourceID: "a")
        let b = LibraryTrack(relativePath: "same.flac", sourceID: "b")
        model.play(a, in: [a,b], bookmarks: ["a": Data([1]), "b": Data([2])])
        try await settle(model)
        XCTAssertTrue(model.moveQueue(fromOffsets: [1], toOffset: 0, expectedIDs: [a.id,b.id], queueID: model.queueID))
        model.playQueuedTrack(b.id); try await settle(model)
        XCTAssertEqual(model.queue.tracks, [b,a])
        XCTAssertEqual(model.selectedTrack, b)
        let bookmarks = await recorder.bookmarks
        XCTAssertEqual(bookmarks, [Data([1]),Data([2])])
        model.reset(); try await settle(model)
    }

    func testEnqueueIntoEmptyQueueDoesNotAutoPlayAndToggleStartsFirst() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        let items = tracks.map { LibraryTrack(relativePath: $0.relativePath, sourceID: "a") }
        XCTAssertEqual(model.enqueue(items, bookmarks: ["a": Data([1])]), 3)
        XCTAssertNil(model.selectedTrack)
        XCTAssertEqual(model.snapshot.state, .idle)
        let idlePlays = await engine.plays
        XCTAssertEqual(idlePlays, 0)
        model.togglePlayback(); try await settle(model)
        XCTAssertEqual(model.selectedTrack, items[0])
        XCTAssertEqual(model.snapshot.state, .playing)
        model.reset(); try await settle(model)
    }

    func testAddingAndRemovingUpcomingTracksPreservesPauseAndPosition() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        let items = tracks.map { LibraryTrack(relativePath: $0.relativePath, sourceID: "a") }
        model.play(items[0], in: [items[0]], bookmarks: ["a": Data([1])])
        try await settle(model)
        model.togglePlayback(); try await settle(model)
        model.seek(to: 31); try await settle(model)
        XCTAssertEqual(model.enqueue(items, bookmarks: ["a": Data([1])]), 2)
        XCTAssertEqual(model.enqueue(items, bookmarks: ["a": Data([1])]), 0)
        XCTAssertTrue(model.removeFromQueue([items[1].id], expectedIDs: items.map(\.id), queueID: model.queueID))
        XCTAssertEqual(model.queue.tracks, [items[0],items[2]])
        XCTAssertEqual(model.selectedTrack, items[0])
        XCTAssertEqual(model.snapshot.state, .paused)
        XCTAssertEqual(model.snapshot.position, 31)
        let plays = await engine.plays
        XCTAssertEqual(plays, 1)
        model.next(); try await settle(model)
        XCTAssertEqual(model.selectedTrack, items[2])
        model.reset(); try await settle(model)
    }

    func testRemovingCurrentUnloadsButRetainsOthersAndRejectsStaleRemoval() async throws {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        model.play(tracks[1], in: tracks, bookmark: Data())
        try await settle(model)
        let id = model.queueID
        XCTAssertFalse(model.removeFromQueue([tracks[1].id], expectedIDs: tracks.reversed().map(\.id), queueID: id))
        XCTAssertFalse(model.removeFromQueue([tracks[1].id], expectedIDs: tracks.map(\.id), queueID: UUID()))
        XCTAssertTrue(model.removeFromQueue([tracks[1].id], expectedIDs: tracks.map(\.id), queueID: id))
        try await settle(model)
        XCTAssertNil(model.selectedTrack)
        XCTAssertEqual(model.snapshot.state, .idle)
        XCTAssertEqual(model.snapshot.duration, 0)
        XCTAssertEqual(model.queue.tracks, [tracks[0],tracks[2]])
        // Legacy single-source playback also retains its access for remaining items.
        model.playQueuedTrack(tracks[2].id)
        try await settle(model)
        XCTAssertEqual(model.selectedTrack, tracks[2])
        model.reset(); try await settle(model)
    }

    func testUnselectedQueuePrunesUnavailableAndExcludedTracks() {
        let model = PlaybackModel(engine: ModelTestEngine(), files: ModelTestFiles())
        let items = tracks.enumerated().map { LibraryTrack(relativePath: $0.element.relativePath, sourceID: $0.offset == 0 ? "a" : "b") }
        XCTAssertEqual(model.enqueue(items, bookmarks: ["a": Data([1]), "b": Data([2])]), 3)
        model.excludeTracks([items[2].id])
        XCTAssertEqual(model.queue.tracks, [items[0],items[1]])
        model.reconcileSources(["b": Data([2])])
        XCTAssertEqual(model.queue.tracks, [items[1]])
        XCTAssertEqual(model.enqueue([items[0]], bookmarks: [:]), 0)
        XCTAssertNil(model.selectedTrack)
    }

    func testRemoveCurrentDuringLoadCannotStartObsoleteSong() async throws {
        let engine = ModelTestEngine(delayLoad: true)
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        await engine.waitForLoad()
        XCTAssertTrue(model.removeFromQueue([tracks[0].id], expectedIDs: tracks.map(\.id), queueID: model.queueID))
        await engine.finishLoad()
        try await settle(model)
        let plays = await engine.plays
        XCTAssertEqual(plays, 0)
        XCTAssertNil(model.selectedTrack)
        XCTAssertEqual(model.queue.tracks, [tracks[1],tracks[2]])
        XCTAssertEqual(model.snapshot.state, .idle)
    }

    func testAddedCrossSourceTrackPlaysOnCompletionAndRemovedTrackCannotFollow() async throws {
        let engine = ModelTestEngine(), recorder = SourceFileRecorder()
        let model = PlaybackModel(engine: engine, files: SourceModelFiles(recorder: recorder))
        let a = LibraryTrack(relativePath: "same.flac", sourceID: "a")
        let b = LibraryTrack(relativePath: "same.flac", sourceID: "b")
        let c = LibraryTrack(relativePath: "later.flac", sourceID: "b")
        model.play(a, in: [a], bookmarks: ["a": Data([1])])
        try await settle(model)
        XCTAssertEqual(model.enqueue([b,c], bookmarks: ["b": Data([2])]), 2)
        let initialPlays = await engine.plays
        XCTAssertEqual(initialPlays, 1)
        await engine.complete()
        try await waitUntil { model.selectedTrack == b && !model.isLoading }
        XCTAssertTrue(model.removeFromQueue([c.id], expectedIDs: [a.id,b.id,c.id], queueID: model.queueID))
        await engine.complete()
        try await waitUntil { model.snapshot.state == .ended }
        XCTAssertEqual(model.selectedTrack, b)
        let bookmarks = await recorder.bookmarks
        XCTAssertEqual(bookmarks, [Data([1]),Data([2])])
        model.reset(); try await settle(model)
    }

    func testEditingUpcomingDuringLoadDoesNotCancelOriginalLoad() async throws {
        let engine = ModelTestEngine(delayLoad: true)
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        let items = tracks.map { LibraryTrack(relativePath: $0.relativePath, sourceID: "a") }
        model.play(items[1], in: [items[1],items[2]], bookmarks: ["a": Data([1])])
        await engine.waitForLoad()
        XCTAssertEqual(model.enqueue([items[0]], at: 0, bookmarks: ["a": Data([1])]), 1)
        XCTAssertTrue(model.removeFromQueue([items[2].id], expectedIDs: [items[0].id,items[1].id,items[2].id], queueID: model.queueID))
        XCTAssertTrue(model.isLoading)
        XCTAssertEqual(model.selectedTrack, items[1])
        await engine.finishLoad()
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing)
        XCTAssertEqual(model.queue.tracks, [items[0],items[1]])
        model.reset(); try await settle(model)
    }

    func testHistoryEventFiresForActualStartsNaturalAdvanceAndReplayOnly() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles(failedPath: "missing.flac"))
        let a = LibraryTrack(relativePath: "one.flac", sourceID: "source")
        let b = LibraryTrack(relativePath: "two.flac", sourceID: "source")
        let missing = LibraryTrack(relativePath: "missing.flac", sourceID: "source")
        let bookmarks = ["source": Data([1])]
        var starts: [LibraryTrack] = []
        model.didStartTrack = { starts.append($0) }

        model.enqueue([a, b], bookmarks: bookmarks)
        XCTAssertTrue(starts.isEmpty)
        model.play(a, in: [a, b], bookmarks: bookmarks)
        try await settle(model)
        XCTAssertEqual(starts, [a])
        model.togglePlayback(); try await settle(model)
        model.seek(to: 12); try await settle(model)
        model.togglePlayback(); try await settle(model)
        XCTAssertEqual(starts, [a])

        await engine.complete()
        try await waitUntil { starts.count == 2 }
        XCTAssertEqual(starts, [a, b])
        await engine.complete()
        try await waitUntil { model.snapshot.state == .ended }
        model.togglePlayback(); try await settle(model)
        XCTAssertEqual(starts, [a, b, b])

        model.play(missing, in: [missing], bookmarks: bookmarks)
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .failed)
        XCTAssertEqual(starts, [a, b, b])
    }

    private func settle(_ model: PlaybackModel) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while (model.isLoading || model.isCommandRunning) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertFalse(model.isLoading || model.isCommandRunning, "Playback operation timed out")
    }

    private func waitForPlays(_ engine: ModelTestEngine, _ count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while await engine.plays < count && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let plays = await engine.plays
        XCTAssertEqual(plays, count)
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(predicate(), "Playback state timed out")
    }
}

struct ModelTestFiles: PlaybackFileProviding {
    var fails = false
    var failedPath: String?
    func open(_ track: LibraryTrack, bookmark: Data) async throws -> ScopedAudioFile {
        if fails { throw PlaybackError.accessDenied }
        if track.relativePath == failedPath { throw PlaybackError.fileUnavailable }
        let root = URL(fileURLWithPath: "/test")
        return ScopedAudioFile(url: root.appending(path: track.relativePath), root: root, access: RecordingAccess(root: root))
    }
}

actor ModelTestEngine: AudioEngine {
    private var value = PlaybackSnapshot()
    private var delayLoad: Bool
    private var pending: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Void, Never>?
    private var delaysSnapshot = false
    private var snapshotPending: CheckedContinuation<Void, Never>?
    private var snapshotWaiter: CheckedContinuation<Void, Never>?
    private(set) var plays = 0
    private(set) var stops = 0
    init(delayLoad: Bool = false) { self.delayLoad = delayLoad }

    func load(_ file: ScopedAudioFile, gain: ReplayGainAdjustment? = nil) async throws -> PlaybackSnapshot {
        if delayLoad {
            delayLoad = false
            await withCheckedContinuation { continuation in
                pending = continuation
                waiter?.resume(); waiter = nil
            }
        }
        try Task.checkCancellation()
        value = PlaybackSnapshot(state: .stopped, duration: 120)
        return value
    }
    func play() async throws -> PlaybackSnapshot {
        try Task.checkCancellation()
        plays += 1; value.state = .playing; value.completedNaturally = false; return value
    }
    func pause() async -> PlaybackSnapshot { value.state = .paused; return value }
    func stop() async -> PlaybackSnapshot { stops += 1; value.state = .stopped; value.position = 0; return value }
    func unload() async -> PlaybackSnapshot { value = PlaybackSnapshot(); return value }
    func seek(to seconds: TimeInterval) async throws -> PlaybackSnapshot {
        value.position = seconds; value.completedNaturally = false
        if seconds >= value.duration { value.state = .ended }
        return value
    }
    func snapshot() async -> PlaybackSnapshot {
        if delaysSnapshot {
            delaysSnapshot = false
            await withCheckedContinuation { continuation in
                snapshotPending = continuation
                snapshotWaiter?.resume(); snapshotWaiter = nil
            }
            return PlaybackSnapshot(state: .ended, position: 120, duration: 120, completedNaturally: true)
        }
        return value
    }
    func setVolume(_ volume: Float) { value.volume = volume }
    func complete() { value.state = .ended; value.completedNaturally = true }
    func fail() { value.state = .failed }
    func delayCompletionSnapshot() { delaysSnapshot = true }
    func waitForSnapshot() async {
        if snapshotPending != nil { return }
        await withCheckedContinuation { snapshotWaiter = $0 }
    }
    func releaseSnapshot() { snapshotPending?.resume(); snapshotPending = nil }
    func waitForLoad() async {
        if pending != nil { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func finishLoad() { pending?.resume(); pending = nil }
}

private actor SourceFileRecorder {
    private(set) var bookmarks: [Data] = []
    func append(_ bookmark: Data) { bookmarks.append(bookmark) }
}
private struct SourceModelFiles: PlaybackFileProviding {
    let recorder: SourceFileRecorder
    func open(_ track: LibraryTrack, bookmark: Data) async throws -> ScopedAudioFile {
        await recorder.append(bookmark)
        let root = URL(fileURLWithPath: "/test")
        return ScopedAudioFile(url: root.appending(path: track.relativePath), root: root, access: RecordingAccess(root: root))
    }
}

extension PlaybackModelTests {
    func testLyricMarkReadsEngineClockAndRejectsOtherSongs() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        _ = try await engine.seek(to: 10.375)
        let time = await model.lyricPosition(for: tracks[0].id)
        XCTAssertEqual(time, 10.375)
        model.togglePlayback()
        try await settle(model)
        let paused = await model.lyricPosition(for: tracks[0].id)
        XCTAssertEqual(paused, 10.375)
        model.next()
        let loading = await model.lyricPosition(for: tracks[1].id)
        XCTAssertNil(loading)
        try await settle(model)
        let wrong = await model.lyricPosition(for: tracks[0].id)
        XCTAssertNil(wrong)
        model.reset()
        try await settle(model)
    }
}

extension PlaybackModelTests {
    func testPreviewStartsPausedTrackAtLineAndRejectsWrongTrackAndEnd() async throws {
        let engine = ModelTestEngine()
        let model = PlaybackModel(engine: engine, files: ModelTestFiles())
        model.play(tracks[0], in: tracks, bookmark: Data())
        try await settle(model)
        model.togglePlayback()
        try await settle(model)
        model.previewLyric(at: 10, for: tracks[1].id)
        model.previewLyric(at: 120, for: tracks[0].id)
        XCTAssertFalse(model.isCommandRunning)
        XCTAssertEqual(model.snapshot.state, .paused)
        model.previewLyric(at: 12.345, for: tracks[0].id)
        try await settle(model)
        XCTAssertEqual(model.snapshot.state, .playing)
        XCTAssertEqual(model.snapshot.position, 12.345)
        let queue = model.queue
        model.previewLyric(at: 20, for: tracks[0].id)
        try await settle(model)
        XCTAssertEqual(model.snapshot.position, 20)
        XCTAssertEqual(model.queue, queue)
        model.reset()
        try await settle(model)
    }
}
