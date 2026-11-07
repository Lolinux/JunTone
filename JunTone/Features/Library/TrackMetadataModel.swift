import Foundation
import Observation

@MainActor
@Observable
final class TrackMetadataModel {
    private(set) var entries: [String: TrackMetadata] = [:]
    private(set) var isLoading = false
    private(set) var warningCount = 0
    @ObservationIgnored private let service: any TrackMetadataProviding
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var requestID = UUID()

    init(service: any TrackMetadataProviding = TrackMetadataService()) { self.service = service }
    deinit { task?.cancel() }

    func value(for track: LibraryTrack) -> TrackMetadata { entries[track.id] ?? TrackMetadata() }

    func load(_ summary: LibraryFolderSummary?) {
        task?.cancel()
        requestID = UUID()
        let id = requestID
        entries = [:]
        warningCount = 0
        isLoading = false
        guard let summary else { return }
        if let saved = summary.indexedMetadata {
            entries = saved
            warningCount = saved.values.filter(\.hasReadWarning).count
            task = nil
            return
        }
        guard let bookmark = summary.bookmarkData else { return }
        isLoading = true
        task = Task { [weak self, service] in
            for track in summary.scan.tracks {
                do {
                    let value = try await service.metadata(for: track, bookmark: bookmark)
                    try Task.checkCancellation()
                    guard let self, self.requestID == id else { return }
                    self.entries[track.id] = value
                    if value.hasReadWarning { self.warningCount += 1 }
                } catch {
                    if error is CancellationError { return }
                    guard let self, self.requestID == id else { return }
                    self.entries[track.id] = TrackMetadata(hasReadWarning: true)
                    self.warningCount += 1
                    AppLog.metadata.warning("Track information unavailable; using fallback display")
                }
            }
            guard let self, self.requestID == id else { return }
            self.isLoading = false
            self.task = nil
        }
    }
}
