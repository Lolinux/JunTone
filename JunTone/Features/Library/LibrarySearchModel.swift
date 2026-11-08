import Foundation
import Observation

@MainActor
@Observable
final class LibrarySearchModel {
    var query = "" { didSet { schedule() } }
    private(set) var results: [LibraryTrack] = []
    private(set) var isSearching = false
    private(set) var errorMessage: String?
    @ObservationIgnored private let index: any LibrarySearching
    @ObservationIgnored private var summary: LibraryFolderSummary?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var requestID = UUID()

    init(index: any LibrarySearching) { self.index = index }
    deinit { task?.cancel() }

    func configure(_ summary: LibraryFolderSummary?) {
        // Availability-only checks must not restart an unchanged SQL query.
        if errorMessage == nil, self.summary?.indexRevision == summary?.indexRevision,
           self.summary?.bookmarkData == summary?.bookmarkData,
           self.summary?.scan.tracks == summary?.scan.tracks { return }
        // Rows from another revision/root must never be clickable in the new context.
        if self.summary?.indexRevision != summary?.indexRevision || self.summary?.bookmarkData != summary?.bookmarkData {
            results = []
        }
        self.summary = summary
        schedule()
    }

    private func schedule() {
        task?.cancel()
        task = nil
        requestID = UUID()
        let id = requestID
        errorMessage = nil
        let searchText = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let summary else { results = []; isSearching = false; return }
        if searchText.isEmpty { results = summary.scan.tracks; isSearching = false; return }
        guard let revision = summary.indexRevision else { results = []; isSearching = false; return }
        isSearching = true
        task = Task { [weak self, index] in
            do {
                try await Task.sleep(for: .milliseconds(200))
                let result = try await index.search(searchText, revision: revision)
                try Task.checkCancellation()
                guard let self, self.requestID == id else { return }
                self.results = result
                self.isSearching = false
                self.task = nil
            } catch {
                guard let self, self.requestID == id else { return }
                self.isSearching = false
                self.task = nil
                if !(error is CancellationError) {
                    self.errorMessage = "无法搜索曲库，请重试或重新扫描。"
                    AppLog.persistence.error("Library search failed")
                }
            }
        }
    }
}
