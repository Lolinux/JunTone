import XCTest
@testable import JunTone

final class LibraryFolderTests: XCTestCase {
    func testEnumerationProgressKeepsFinalCountsForLargeGeneratedTree() async throws {
        let root = try temporaryDirectory()
        for index in 0..<1200 { try Data().write(to: root.appending(path: "generated-\(index).flac")) }
        try Data().write(to: root.appending(path: "notes.txt"))
        let recorder = EnumerationProgressRecorder()
        let result = try await AudioFolderScanner().scan(root, progress: { await recorder.record($0) })
        XCTAssertEqual(result.audioCount, 1200)
        let updates = await recorder.updates
        XCTAssertEqual(updates.last, FolderEnumerationUpdate(found: 1200, visited: 1201))
        XCTAssertEqual(updates.map(\.found), updates.map(\.found).sorted())
        XCTAssertLessThan(updates.count, 1200, "Progress must not queue one UI update per file")
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testRecursiveScanCountsOnlyVisibleRegularFLACFiles() async throws {
        let root = try temporaryDirectory()
        let nested = root.appending(path: "中文 空格 & 子目录")
        let hidden = root.appending(path: ".hidden")
        let fakeDirectory = root.appending(path: "directory.flac")
        for directory in [nested, hidden, fakeDirectory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        // Enumeration fixtures, deliberately not playable audio.
        for file in [root.appending(path: "one.flac"), nested.appending(path: "two.FLAC"),
                     root.appending(path: "not-music.txt"), root.appending(path: ".hidden.flac"),
                     hidden.appending(path: "three.flac")] {
            try Data().write(to: file)
        }
        try FileManager.default.createSymbolicLink(at: root.appending(path: "linked.flac"), withDestinationURL: root.appending(path: "one.flac"))
        try FileManager.default.createSymbolicLink(at: root.appending(path: "linked-directory"), withDestinationURL: nested)

        let result = try await AudioFolderScanner().scan(root)
        XCTAssertEqual(result.audioCount, 2)
        XCTAssertEqual(result.skippedItemCount, 0)
        XCTAssertEqual(Set(result.tracks.map(\.relativePath)), ["one.flac", "中文 空格 & 子目录/two.FLAC"])
    }

    func testEmptyFolderIsValid() async throws {
        let result = try await AudioFolderScanner().scan(temporaryDirectory())
        XCTAssertEqual(result.audioCount, 0)
    }

    func testMissingFolderAndFileRootFailInsteadOfReturningZero() async throws {
        let root = try temporaryDirectory()
        let file = root.appending(path: "file.flac")
        try Data().write(to: file)
        for url in [root.appending(path: "missing"), file] {
            do {
                _ = try await AudioFolderScanner().scan(url)
                XCTFail("An inaccessible root must not be treated as an empty music folder")
            } catch {
                XCTAssertEqual(error as? LibraryFolderError, .folderUnavailable)
            }
        }
    }

    func testCancelledScanThrowsCancellation() async throws {
        let root = try temporaryDirectory()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AudioFolderScanner().scan(root)
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled scan must not publish a successful count")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testBookmarkStorePersistsAcrossInstances() throws {
        let file = try temporaryDirectory().appending(path: "settings/folder.bookmark")
        let first = FolderBookmarkStore(fileURL: file)
        XCTAssertNil(try first.load())
        try first.save(Data([1, 2, 3]))
        XCTAssertEqual(try FolderBookmarkStore(fileURL: file).load(), Data([1, 2, 3]))
        try first.save(Data([4, 5]))
        XCTAssertEqual(try FolderBookmarkStore(fileURL: file).load(), Data([4, 5]))
    }

    func testSelectBalancesScopeAndSavesOnlyAfterScan() async throws {
        let root = try temporaryDirectory()
        let environment = BookmarkEnvironment(url: root)
        let service = LibraryFolderService(store: environment, access: environment, scanner: FixedScanner())
        let result = try await service.select(root)
        XCTAssertEqual(result.scan.audioCount, 13)
        XCTAssertEqual(environment.snapshot, .init(starts: 1, stops: 1, saves: 1, creations: 1))
    }

    func testNoSavedFolderDoesNotRequestAccess() async throws {
        let environment = BookmarkEnvironment(url: try temporaryDirectory())
        let service = LibraryFolderService(store: environment, access: environment, scanner: FixedScanner())
        let result = try await service.restore()
        XCTAssertNil(result)
        XCTAssertEqual(environment.snapshot.starts, 0)
    }

    func testRestoreRenewsOnlyStaleBookmarks() async throws {
        for stale in [false, true] {
            let environment = BookmarkEnvironment(url: try temporaryDirectory(), saved: Data([1]), stale: stale)
            let service = LibraryFolderService(store: environment, access: environment, scanner: FixedScanner())
            let result = try await service.restore()
            XCTAssertEqual(result?.scan.audioCount, 13)
            XCTAssertEqual(environment.snapshot, .init(starts: 1, stops: 1, saves: stale ? 1 : 0, creations: stale ? 1 : 0))
        }
    }

    func testDeniedAccessNeverScansOrStopsUnacquiredScope() async throws {
        let root = try temporaryDirectory()
        let environment = BookmarkEnvironment(url: root, allowsAccess: false)
        let service = LibraryFolderService(store: environment, access: environment, scanner: FixedScanner())
        do {
            _ = try await service.select(root)
            XCTFail("Expected denied access")
        } catch { XCTAssertEqual(error as? LibraryFolderError, .authorizationInvalid) }
        XCTAssertEqual(environment.snapshot, .init(starts: 1, stops: 0, saves: 0, creations: 0))
    }

    func testScanFailureOrCancellationReleasesScopeAndPreservesBookmark() async throws {
        for cancelled in [false, true] {
            let root = try temporaryDirectory()
            let environment = BookmarkEnvironment(url: root, saved: Data([1]))
            let scanner = FixedScanner(failure: cancelled ? CancellationError() : LibraryFolderError.folderUnavailable)
            let service = LibraryFolderService(store: environment, access: environment, scanner: scanner)
            do {
                _ = try await service.select(root)
                XCTFail("Expected scan failure")
            } catch {
                if cancelled { XCTAssertTrue(error is CancellationError) }
                else { XCTAssertEqual(error as? LibraryFolderError, .folderUnavailable) }
            }
            XCTAssertEqual(environment.snapshot, .init(starts: 1, stops: 1, saves: 0, creations: 0))
            XCTAssertEqual(try environment.load(), Data([1]))
        }
    }

    func testSaveFailureIsReportedAndScopeReleased() async throws {
        let root = try temporaryDirectory()
        let environment = BookmarkEnvironment(url: root, failSave: true)
        let service = LibraryFolderService(store: environment, access: environment, scanner: FixedScanner())
        do {
            _ = try await service.select(root)
            XCTFail("Expected save failure")
        } catch { XCTAssertEqual(error as? LibraryFolderError, .bookmarkSaveFailed) }
        XCTAssertEqual(environment.snapshot.stops, 1)
    }

    func testCancellationDuringBookmarkCreationDoesNotSave() async throws {
        let root = try temporaryDirectory()
        let environment = BookmarkEnvironment(url: root, saved: Data([1]), cancelDuringCreation: true)
        let service = LibraryFolderService(store: environment, access: environment, scanner: FixedScanner())
        let operation = Task { try await service.select(root) }
        do {
            _ = try await operation.value
            XCTFail("Cancellation after bookmark creation must preserve the old selection")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(environment.snapshot, .init(starts: 1, stops: 1, saves: 0, creations: 1))
        XCTAssertEqual(try environment.load(), Data([1]))
    }

    func testCorruptedBookmarkIsRecoverable() async throws {
        XCTAssertThrowsError(try SecurityScopedFolderAccess().resolveBookmark(Data("invalid bookmark".utf8)))
    }
}

private actor EnumerationProgressRecorder {
    private(set) var updates: [FolderEnumerationUpdate] = []
    func record(_ update: FolderEnumerationUpdate) { updates.append(update) }
}

private struct FixedScanner: FolderScanning {
    var failure: (any Error)?

    func scan(_ url: URL) async throws -> FolderScanResult {
        if let failure { throw failure }
        return FolderScanResult(audioCount: 13, skippedItemCount: 0)
    }
}

private final class BookmarkEnvironment: FolderBookmarkStoring, FolderAccessProviding, @unchecked Sendable {
    struct Snapshot: Equatable {
        var starts = 0
        var stops = 0
        var saves = 0
        var creations = 0
    }

    private let lock = NSLock()
    private var counters = Snapshot()
    private var saved: Data?
    private let url: URL
    private let stale: Bool
    private let allowsAccess: Bool
    private let failSave: Bool
    private let cancelDuringCreation: Bool

    init(url: URL, saved: Data? = nil, stale: Bool = false, allowsAccess: Bool = true, failSave: Bool = false, cancelDuringCreation: Bool = false) {
        self.url = url
        self.saved = saved
        self.stale = stale
        self.allowsAccess = allowsAccess
        self.failSave = failSave
        self.cancelDuringCreation = cancelDuringCreation
    }

    var snapshot: Snapshot { lock.withLock { counters } }
    func load() throws -> Data? { lock.withLock { saved } }
    func save(_ data: Data) throws {
        if failSave { throw CocoaError(.fileWriteOutOfSpace) }
        lock.withLock { counters.saves += 1; saved = data }
    }
    func createBookmark(for url: URL) throws -> Data {
        lock.withLock { counters.creations += 1 }
        if cancelDuringCreation { withUnsafeCurrentTask { $0?.cancel() } }
        return Data([2])
    }
    func resolveBookmark(_ data: Data) throws -> ResolvedFolder { ResolvedFolder(url: url, isStale: stale) }
    func startAccess(to url: URL) -> Bool {
        lock.withLock { counters.starts += 1 }
        return allowsAccess
    }
    func stopAccess(to url: URL) { lock.withLock { counters.stops += 1 } }
}
