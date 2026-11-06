import Foundation
import Observation

@MainActor
@Observable
final class LibraryFolderModel {
    private(set) var summary: LibraryFolderSummary?
    private(set) var isWorking = false
    private(set) var errorMessage: String?
    private(set) var statusMessage: String?
    private(set) var revision = 0
    private(set) var activity: LibraryImportActivity?
    var scanProgress: LibraryScanProgress? { activity?.state == .running ? activity?.progress : nil }
    var isCancelling: Bool { activity?.state == .cancelling }
    var canCancel: Bool { isWorking && !isCancelling && activity?.progress != .saving }

    @ObservationIgnored private let service: any LibraryFolderServing
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var requestID = UUID()
    @ObservationIgnored private var didRestore = false

    init(service: any LibraryFolderServing = LibraryFolderService()) {
        self.service = service
    }

    deinit { task?.cancel() }

    func restoreIfNeeded() {
        guard !didRestore else { return }
        didRestore = true
        restore()
    }

    func restore() {
        perform(.restore)
    }

    func select(_ url: URL) {
        perform(.select(url))
    }

    func rescan() { perform(.rescan) }

    func cancel() {
        // Once the atomic save starts, publish its outcome instead of claiming a
        // late cancellation preserved an index that may already have committed.
        guard canCancel else { return }
        activity?.state = .cancelling
        task?.cancel()
    }

    func dismissActivity() {
        guard !isWorking else { return }
        activity = nil
        statusMessage = nil
    }

    func pickerFailed() {
        errorMessage = "无法打开文件夹选择窗口，请重试。"
        AppLog.library.error("Folder picker failed")
    }

    private enum Action: Sendable {
        case restore
        case select(URL)
        case rescan

        var operation: LibraryImportActivity.Operation {
            switch self {
            case .restore: .restore
            case .select: .select
            case .rescan: .rescan
            }
        }
    }

    private func perform(_ action: Action) {
        task?.cancel()
        let id = UUID()
        requestID = id
        isWorking = true
        errorMessage = nil
        statusMessage = nil
        activity = LibraryImportActivity(operation: action.operation, startedAt: Date(), progress: action.operation == .restore ? .restoring : .enumerating)

        task = Task { [weak self, service] in
            let progress: LibraryProgressHandler = { [weak self] value in
                await self?.updateProgress(value, requestID: id)
            }
            do {
                let result: LibraryFolderSummary?
                switch action {
                case .restore: result = try await service.restore(progress: progress)
                case .select(let url): result = try await service.select(url, progress: progress)
                case .rescan: result = try await service.rescan(progress: progress)
                }
                try Task.checkCancellation()
                guard let self, self.requestID == id else { return }
                self.summary = result
                self.revision &+= 1
                self.isWorking = false
                self.finishActivity(.completed(result?.scan.flacCount ?? 0))
                if case .restore = action { self.activity = nil }
                self.task = nil
                AppLog.library.info("Folder access and enumeration completed")
            } catch {
                guard let self, self.requestID == id else { return }
                self.isWorking = false
                self.task = nil
                if error is CancellationError {
                    self.finishActivity(.cancelled)
                    self.statusMessage = "已取消扫描。"
                } else {
                    self.finishActivity(.failed)
                    if case .restore = action { self.summary = nil }
                    self.errorMessage = error.localizedDescription
                    AppLog.library.error("Folder access or enumeration failed")
                }
            }
        }
    }

    private func updateProgress(_ value: LibraryScanProgress, requestID: UUID) {
        guard self.requestID == requestID, isWorking, !isCancelling else { return }
        activity?.progress = value
    }

    private func finishActivity(_ state: LibraryImportActivity.State) {
        activity?.state = state
        activity?.finishedAt = Date()
    }
}
