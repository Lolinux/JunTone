import Foundation
import Observation

protocol LibraryRowsPreparing: Sendable {
    func prepare(_ tracks: [LibraryTrack], in library: MusicLibrarySnapshot, order: [KeyPathComparator<LibraryTableRow>]) async throws -> [LibraryTableRow]
}

/// Serial background work. A cancelled queued request never starts another sort.
actor LibraryRowsPreparer: LibraryRowsPreparing {
    func prepare(_ tracks: [LibraryTrack], in library: MusicLibrarySnapshot, order: [KeyPathComparator<LibraryTableRow>]) throws -> [LibraryTableRow] {
        try Task.checkCancellation()
        var comparisons = 0
        let comparators = LibraryTableData.comparators(order)
        let rows = LibraryTableData.unsortedRows(tracks, in: library)
        let sorted = try rows.sorted { lhs, rhs in
            comparisons += 1
            if comparisons & 255 == 0 { try Task.checkCancellation() }
            for comparator in comparators {
                let result = comparator.compare(lhs, rhs)
                if result != .orderedSame { return result == .orderedAscending }
            }
            return false
        }
        try Task.checkCancellation()
        return sorted
    }
}

@MainActor
@Observable
final class LibraryRowsModel {
    private(set) var rows: [LibraryTableRow] = []
    private(set) var isPreparing = false
    private(set) var errorMessage: String?
    private(set) var resultRevision = UUID()
    @ObservationIgnored private let preparer: any LibraryRowsPreparing
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var requestID = UUID()
    @ObservationIgnored private var tracks: [LibraryTrack]?
    @ObservationIgnored private var revision: String?
    @ObservationIgnored private var folders: [MusicFolder] = []
    @ObservationIgnored private var order: [KeyPathComparator<LibraryTableRow>] = []

    init(preparer: any LibraryRowsPreparing = LibraryRowsPreparer()) { self.preparer = preparer }
    deinit { task?.cancel() }

    func update(_ tracks: [LibraryTrack], in library: MusicLibrarySnapshot, order: [KeyPathComparator<LibraryTableRow>]) {
        let sameContext = self.tracks == tracks && revision == library.revision && folders == library.folders
        guard !sameContext || self.order != order || errorMessage != nil else { return }
        task?.cancel(); requestID = UUID()
        let id = requestID
        self.tracks = tracks; revision = library.revision; folders = library.folders; self.order = order
        errorMessage = nil
        isPreparing = !tracks.isEmpty
        // A sort change can retain the same valid songs. A different filter,
        // source or library must not leave old rows available for activation.
        if !sameContext || tracks.isEmpty { rows = [] }
        guard !tracks.isEmpty else { task = nil; resultRevision = UUID(); return }
        task = Task { [weak self, preparer] in
            do {
                let rows = try await preparer.prepare(tracks, in: library, order: order)
                try Task.checkCancellation()
                guard let self, self.requestID == id else { return }
                self.rows = rows
                self.isPreparing = false; self.resultRevision = UUID(); self.task = nil
            } catch {
                guard let self, self.requestID == id else { return }
                self.isPreparing = false; self.task = nil
                if !(error is CancellationError) {
                    self.errorMessage = "无法整理歌曲列表，请重试。"
                    AppLog.library.error("Library row preparation failed")
                }
            }
        }
    }
}
