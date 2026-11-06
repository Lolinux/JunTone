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
    private(set) var scanProgress: LibraryScanProgress?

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
        task?.cancel()
        task = nil
        requestID = UUID()
        isWorking = false
        scanProgress = nil
        statusMessage = "已取消扫描。"
    }

    func pickerFailed() {
        errorMessage = "无法打开文件夹选择窗口，请重试。"
        AppLog.library.error("Folder picker failed")
    }

    private enum Action: Sendable {
        case restore
        case select(URL)
        case rescan
    }

    private func perform(_ action: Action) {
        task?.cancel()
        let id = UUID()
        requestID = id
        isWorking = true
        errorMessage = nil
        statusMessage = nil
        scanProgress = nil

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
                self.scanProgress = nil
                self.task = nil
                AppLog.library.info("Folder access and enumeration completed")
            } catch {
                guard let self, self.requestID == id else { return }
                self.isWorking = false
                self.scanProgress = nil
                self.task = nil
                if error is CancellationError {
                    self.statusMessage = "已取消扫描。"
                } else {
                    if case .restore = action { self.summary = nil }
                    self.errorMessage = error.localizedDescription
                    AppLog.library.error("Folder access or enumeration failed")
                }
            }
        }
    }

    private func updateProgress(_ value: LibraryScanProgress, requestID: UUID) {
        guard self.requestID == requestID, isWorking else { return }
        scanProgress = value
    }
}
