import XCTest
@testable import JunTone

@MainActor
final class LibraryFolderModelTests: XCTestCase {
    func testCancelledScanCannotPublishLateProgress() async throws {
        let service = ControlledFolderService()
        let model = LibraryFolderModel(service: service)
        model.restore()
        await service.waitForRestore()
        XCTAssertEqual(model.scanProgress, .metadata(completed: 1, total: 100))
        model.cancel()
        await service.reportLateProgress()
        XCTAssertNil(model.scanProgress)
        XCTAssertTrue(model.isWorking)
        XCTAssertTrue(model.isCancelling)
        XCTAssertFalse(model.canCancel)
        await service.completeRestore()
        await service.waitForCompletion()
        try await waitForIdle(model)
        XCTAssertEqual(model.activity?.state, .cancelled)
        XCTAssertNil(model.scanProgress)
        XCTAssertNil(model.summary)
    }

    func testBackgroundOperationRetainsLibraryUntilCleanupAndCanBeDismissed() async throws {
        let service = ControlledFolderService()
        let model = LibraryFolderModel(service: service)
        model.select(URL(fileURLWithPath: "/test/kept"))
        try await waitForIdle(model)
        XCTAssertEqual(model.activity?.state, .completed)
        model.restore()
        await service.waitForRestore()
        XCTAssertEqual(model.summary?.name, "kept")
        XCTAssertTrue(model.canCancel)
        model.dismissActivity()
        XCTAssertNotNil(model.activity, "A running task must remain visible")
        model.cancel()
        XCTAssertEqual(model.summary?.name, "kept")
        XCTAssertEqual(model.activity?.state, .cancelling)
        await service.completeRestore()
        await service.waitForCompletion()
        try await waitForIdle(model)
        XCTAssertEqual(model.summary?.name, "kept")
        XCTAssertEqual(model.activity?.state, .cancelled)
        model.dismissActivity()
        XCTAssertNil(model.activity)
        XCTAssertEqual(model.summary?.name, "kept")
    }

    func testSavePhaseCannotClaimLateCancellationAfterCommit() async throws {
        let service = ControlledFolderService()
        let model = LibraryFolderModel(service: service)
        model.restore()
        await service.waitForRestore()
        await service.reportSaving()
        XCTAssertFalse(model.canCancel)
        model.cancel()
        XCTAssertFalse(model.isCancelling)
        await service.completeRestore()
        await service.waitForCompletion()
        try await waitForIdle(model)
        XCTAssertEqual(model.summary?.name, "old")
        XCTAssertNil(model.errorMessage)
    }

    func testImportProgressUsesKnownTotalOnly() {
        var activity = LibraryImportActivity(operation: .select, progress: .enumerating)
        XCTAssertNil(activity.fraction)
        activity.progress = .discovering(found: 1500, visited: 2000)
        XCTAssertNil(activity.fraction, "Directory discovery has no known total")
        activity.progress = .metadata(completed: 2500, total: 10000)
        XCTAssertEqual(activity.fraction, 0.25)
        activity.progress = .saving
        XCTAssertNil(activity.fraction, "Metadata completion is not a completed database save")
    }

    func testCancelledTaskCannotPublishLateResult() async throws {
        let service = ControlledFolderService()
        let model = LibraryFolderModel(service: service)
        model.restore()
        await service.waitForRestore()
        model.cancel()
        await service.completeRestore()
        await service.waitForCompletion()
        // Allow the cancelled model task to handle the completed service call.
        for _ in 0..<10 { await Task.yield() }
        XCTAssertNil(model.summary)
        XCTAssertFalse(model.isWorking)
        XCTAssertEqual(model.statusMessage, "已取消扫描。")
    }

    func testReplacedTaskCannotOverwriteNewSelection() async throws {
        let service = ControlledFolderService()
        let model = LibraryFolderModel(service: service)
        model.restore()
        await service.waitForRestore()
        model.select(URL(fileURLWithPath: "/test/new"))
        try await waitForIdle(model)
        XCTAssertEqual(model.summary?.name, "new")
        await service.completeRestore()
        await service.waitForCompletion()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(model.summary?.name, "new")
        XCTAssertNil(model.errorMessage)
    }

    func testRestoreFailureShowsRecoveryMessage() async throws {
        let model = LibraryFolderModel(service: FailingFolderService())
        model.restoreIfNeeded()
        try await waitForIdle(model)
        XCTAssertNil(model.summary)
        XCTAssertEqual(model.errorMessage, LibraryFolderError.authorizationInvalid.localizedDescription)
        XCTAssertFalse(model.isWorking)
    }

    func testCompletedOperationCarriesIncrementalReportWithoutReplacingItOnDismiss() async throws {
        let report = LibraryScanReport(added: 0, refreshed: 0, removed: 0, reused: 12)
        let model = LibraryFolderModel(service: ControlledFolderService(report: report))
        model.select(URL(fileURLWithPath: "/test/library"))
        try await waitForIdle(model)
        XCTAssertEqual(model.activity?.scanReport, report)
        XCTAssertTrue(model.activity?.scanReport?.isUnchanged == true)
        model.dismissActivity()
        XCTAssertNil(model.activity)
        XCTAssertEqual(model.summary?.scanReport, report)
    }

    private func waitForIdle(_ model: LibraryFolderModel) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while model.isWorking && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertFalse(model.isWorking, "Model operation timed out")
    }
}

private actor ControlledFolderService: LibraryFolderServing {
    private let report: LibraryScanReport?
    init(report: LibraryScanReport? = nil) { self.report = report }
    private var pending: CheckedContinuation<LibraryFolderSummary?, Never>?
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var finishWaiter: CheckedContinuation<Void, Never>?
    private var completed = false
    private var progress: LibraryProgressHandler?

    func restore(progress: LibraryProgressHandler?) async throws -> LibraryFolderSummary? {
        self.progress = progress
        await progress?(.metadata(completed: 1, total: 100))
        let result = await withCheckedContinuation { continuation in
            pending = continuation
            startWaiter?.resume()
            startWaiter = nil
        }
        completed = true
        finishWaiter?.resume()
        finishWaiter = nil
        return result
    }

    func reportLateProgress() async { await progress?(.metadata(completed: 99, total: 100)) }
    func reportSaving() async { await progress?(.saving) }

    func select(_ url: URL, progress: LibraryProgressHandler?) async throws -> LibraryFolderSummary {
        LibraryFolderSummary(name: url.lastPathComponent, scan: FolderScanResult(audioCount: 1, skippedItemCount: 0), scanReport: report)
    }

    func waitForRestore() async {
        if pending != nil { return }
        await withCheckedContinuation { startWaiter = $0 }
    }

    func completeRestore() {
        pending?.resume(returning: LibraryFolderSummary(name: "old", scan: FolderScanResult(audioCount: 99, skippedItemCount: 0)))
        pending = nil
    }

    func waitForCompletion() async {
        if completed { return }
        await withCheckedContinuation { finishWaiter = $0 }
    }
}

private struct FailingFolderService: LibraryFolderServing {
    func restore(progress: LibraryProgressHandler?) async throws -> LibraryFolderSummary? { throw LibraryFolderError.authorizationInvalid }
    func select(_ url: URL, progress: LibraryProgressHandler?) async throws -> LibraryFolderSummary { throw LibraryFolderError.authorizationInvalid }
}
