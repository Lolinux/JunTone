import Foundation
import Observation

@MainActor
@Observable
final class LyricsModel {
    private(set) var request: LyricsRequest?
    private(set) var result = LyricsLoadResult()
    private(set) var isLoading = false
    private(set) var documentRevision = UUID()
    @ObservationIgnored private let service: any LyricsServing
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var configured = false

    init(service: any LyricsServing = LocalLyricsService()) { self.service = service }
    deinit { operation?.cancel() }
    func configure(_ request: LyricsRequest?) {
        guard !configured || self.request != request else { return }
        configured = true; self.request = request
        result = LyricsLoadResult(folderName: result.folderName)
        documentRevision = UUID()
        run(nil)
    }
    func perform(_ action: LyricsAction) { run(action) }
    func saveEdit(_ export: LyricExport, for trackID: String, to url: URL) async throws {
        // A natural track change may cancel a lookup, but must not cancel or redirect a save.
        try await service.perform(.saveEdit(trackID, export, url))
        if request?.track.id == trackID { run(nil) }
    }
    func saveOnline(_ match: OnlineLyricMatch, for trackID: String) async throws {
        try await service.perform(.saveOnline(trackID, match.lrc))
        if request?.track.id == trackID { run(nil) }
    }
    func reportImportError() { result.error = "无法打开所选位置，请重试。" }
    private func run(_ action: LyricsAction?) {
        operation?.cancel()
        let token = UUID(); generation = token
        let request = request
        isLoading = true
        operation = Task { [weak self, service] in
            do {
                if let action { try await service.perform(action) }
                try Task.checkCancellation()
                let value = try await service.load(request)
                guard let self, !Task.isCancelled, self.generation == token else { return }
                self.result = value
                self.documentRevision = UUID()
                self.isLoading = false
            } catch {
                guard let self, !Task.isCancelled, self.generation == token else { return }
                if !(error is CancellationError) {
                    self.result.error = (error as? LyricsError)?.localizedDescription ?? "歌词操作未完成，请检查文件访问权限或可用空间后重试。"
                }
                self.isLoading = false
            }
        }
    }
}
