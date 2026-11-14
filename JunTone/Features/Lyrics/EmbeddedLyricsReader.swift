import AVFoundation
import Foundation

protocol EmbeddedLyricsReading: Sendable {
    func read(_ file: ScopedAudioFile) async throws -> LyricsDocument?
}

actor NativeEmbeddedLyricsReader: EmbeddedLyricsReading {
    func read(_ file: ScopedAudioFile) async throws -> LyricsDocument? {
        defer { withExtendedLifetime(file) {} }
        try Task.checkCancellation()
        let asset = AVURLAsset(url: file.url)
        return try await withTaskCancellationHandler {
            let items = try await asset.load(.metadata)
            var plain: LyricsDocument?
            var failure: (any Error)?
            var foundField = false
            for item in items {
                try Task.checkCancellation()
                let key = (item.key as? String)?.uppercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "_", with: "") ?? ""
                guard ["LYRICS", "SYNCEDLYRICS", "UNSYNCEDLYRICS", "USLT"].contains(key) ||
                        item.identifier == .iTunesMetadataLyrics || item.identifier == .id3MetadataUnsynchronizedLyric else { continue }
                foundField = true
                do {
                    guard let text = try await item.load(.stringValue), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    let document = try parse(text)
                    if document.isTimed { return document }
                    if plain == nil { plain = document }
                } catch is CancellationError { throw CancellationError() }
                catch { failure = error }
            }
            try Task.checkCancellation()
            if let plain { return plain }
            if let failure { throw failure }
            // Some containers expose lyrics through the asset property only.
            if !foundField, let text = try await asset.load(.lyrics), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try Task.checkCancellation()
                return try parse(text)
            }
            return nil
        } onCancel: { asset.cancelLoading() }
    }

    private func parse(_ text: String) throws -> LyricsDocument {
        try Task.checkCancellation()
        guard text.utf8.count <= LyricsDocument.maximumBytes else { throw LyricsError.tooLarge }
        return try LyricsDocument.parse(Data(text.utf8))
    }
}
