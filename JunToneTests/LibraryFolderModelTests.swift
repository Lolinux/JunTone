import XCTest
@testable import JunTone

@MainActor
final class LibraryFolderModelTests: XCTestCase {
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

    private func waitForIdle(_ model: LibraryFolderModel) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while model.isWorking && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertFalse(model.isWorking, "Model operation timed out")
    }
}

private actor ControlledFolderService: LibraryFolderServing {
    private var pending: CheckedContinuation<LibraryFolderSummary?, Never>?
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var finishWaiter: CheckedContinuation<Void, Never>?
    private var completed = false

    func restore() async throws -> LibraryFolderSummary? {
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

    func select(_ url: URL) async throws -> LibraryFolderSummary {
        LibraryFolderSummary(name: url.lastPathComponent, scan: FolderScanResult(flacCount: 1, skippedItemCount: 0))
    }

    func waitForRestore() async {
        if pending != nil { return }
        await withCheckedContinuation { startWaiter = $0 }
    }

    func completeRestore() {
        pending?.resume(returning: LibraryFolderSummary(name: "old", scan: FolderScanResult(flacCount: 99, skippedItemCount: 0)))
        pending = nil
    }

    func waitForCompletion() async {
        if completed { return }
        await withCheckedContinuation { finishWaiter = $0 }
    }
}

private struct FailingFolderService: LibraryFolderServing {
    func restore() async throws -> LibraryFolderSummary? { throw LibraryFolderError.authorizationInvalid }
    func select(_ url: URL) async throws -> LibraryFolderSummary { throw LibraryFolderError.authorizationInvalid }
}
