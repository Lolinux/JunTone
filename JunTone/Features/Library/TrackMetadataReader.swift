import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct TrackMetadata: Equatable, Sendable {
    let title: String?
    let artist: String?
    let album: String?
    let artwork: Data?
    let hasReadWarning: Bool
    let albumArtist: String?
    let discNumber: Int?
    let trackNumber: Int?
    let supplement: SongSupplement?

    init(title: String? = nil, artist: String? = nil, album: String? = nil, artwork: Data? = nil, hasReadWarning: Bool = false,
         albumArtist: String? = nil, discNumber: Int? = nil, trackNumber: Int? = nil, supplement: SongSupplement? = nil) {
        self.supplement = supplement
        self.title = Self.cleaned(title)
        self.artist = Self.cleaned(artist)
        self.album = Self.cleaned(album)
        self.artwork = artwork
        self.hasReadWarning = hasReadWarning
        self.albumArtist = Self.cleaned(albumArtist)
        self.discNumber = discNumber.flatMap { $0 > 0 ? $0 : nil }
        self.trackNumber = trackNumber.flatMap { $0 > 0 ? $0 : nil }
    }

    func displayTitle(for track: LibraryTrack) -> String { title ?? track.title }
    var displayArtist: String { artist ?? "未知艺术家" }
    var displayAlbum: String { album ?? "未知专辑" }
    var byteCost: Int {
        let text = [title, artist, album, albumArtist].reduce(0) { $0 + ($1?.utf8.count ?? 0) }
        return text + (artwork?.count ?? 0) + 1
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

protocol TrackMetadataReading: Sendable {
    func read(_ file: ScopedAudioFile) async throws -> TrackMetadata
}

actor NativeTrackMetadataReader: TrackMetadataReading {
    private var thumbnails = ArtworkThumbnailCache()
    func read(_ file: ScopedAudioFile) async throws -> TrackMetadata {
        defer { withExtendedLifetime(file) {} }
        try Task.checkCancellation()
        // FLAC exposes Vorbis comments here even when commonMetadata is empty.
        let format = try SupportedAudioFormat.inspect(file.url)
        let asset = AVURLAsset(url: file.url)
        let items = try await asset.load(.metadata)
        var title: String?
        var artist: String?
        var album: String?
        var albumArtist: String?
        var discNumber: Int?
        var trackNumber: Int?
        var artwork: Data?
        var warning = false
        var nativeInfoFields: Set<String> = []
        for item in items {
            try Task.checkCancellation()
            let field: String?
            switch item.commonKey {
            case .commonKeyTitle: field = "TITLE"
            case .commonKeyArtist: field = "ARTIST"
            case .commonKeyAlbumName: field = "ALBUM"
            case .commonKeyArtwork: field = "ARTWORK"
            default: field = (item.key as? String)?.uppercased()
            }
            do {
                switch field {
                case "TITLE", "ARTIST", "ALBUM":
                    guard let raw = try await item.load(.stringValue) else { continue }
                    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty else { continue }
                    let isInfo = item.identifier?.rawValue.hasPrefix("caaf/info-") == true
                    if field == "TITLE" && title == nil { title = value; if isInfo { nativeInfoFields.insert("TITLE") } }
                    if field == "ARTIST" && artist == nil { artist = value; if isInfo { nativeInfoFields.insert("ARTIST") } }
                    if field == "ALBUM" && album == nil { album = value; if isInfo { nativeInfoFields.insert("ALBUM") } }
                case "ARTWORK", "METADATA_BLOCK_PICTURE":
                    guard artwork == nil else { continue }
                    if let data = try await item.load(.dataValue) {
                        artwork = thumbnails.image(from: data)
                        if artwork == nil { warning = true }
                    }
                case "ALBUMARTIST", "ALBUM ARTIST", "ALBUM_ARTIST", "TPE2", "TP2", "AART":
                    if albumArtist == nil, let value = try await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                        albumArtist = value
                    }
                case "DISCNUMBER", "DISC", "TPOS", "TPA", "DISK", "TRACKNUMBER", "TRACK", "TRCK", "TRK", "TRKN":
                    let isDisc = field == "DISCNUMBER" || field == "DISC" || field == "TPOS" || field == "TPA" || field == "DISK"
                    guard (isDisc ? discNumber : trackNumber) == nil else { continue }
                    let number: Int?
                    if (field == "DISK" || field == "TRKN"), let data = try await item.load(.dataValue),
                       data.count == 6 || data.count == 8 {
                        number = data.dropFirst(2).prefix(2).reduce(0) { ($0 << 8) | Int($1) }
                    } else {
                        number = Self.parseNumber(try await item.load(.stringValue))
                    }
                    if let number, number > 0 {
                        if isDisc { discNumber = number } else { trackNumber = number }
                    }
                default: break
                }
            } catch {
                if error is CancellationError { throw error }
                warning = true
            }
        }
        if format.format == .wav {
            do {
                let info = try WAVInfoMetadata.read(file.url)
                if title == nil || nativeInfoFields.contains("TITLE") { title = info["TITLE"] ?? title }
                if artist == nil || nativeInfoFields.contains("ARTIST") { artist = info["ARTIST"] ?? artist }
                if album == nil || nativeInfoFields.contains("ALBUM") { album = info["ALBUM"] ?? album }
            } catch {
                if error is CancellationError { throw error }
                warning = true
            }
        }
        try Task.checkCancellation()
        if warning { AppLog.metadata.warning("Some embedded metadata could not be read") }
        return TrackMetadata(title: title, artist: artist, album: album, artwork: artwork, hasReadWarning: warning,
                             albumArtist: albumArtist, discNumber: discNumber, trackNumber: trackNumber)
    }

    private static func parseNumber(_ raw: String?) -> Int? {
        guard let raw,
              let first = raw.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first,
              let number = Int(first.trimmingCharacters(in: .whitespacesAndNewlines)), number > 0 else { return nil }
        return number
    }
}

/// Albums commonly embed identical covers in every file. Hash only bounded input;
/// retain thumbnails, never the original image or a filename.
struct ArtworkThumbnailCache {
    private var entries: [SHA256.Digest: Data] = [:]
    private var bytes = 0
    let maximumEntries: Int
    let maximumBytes: Int

    init(maximumEntries: Int = 64, maximumBytes: Int = 8 * 1024 * 1024) {
        self.maximumEntries = max(1, maximumEntries)
        self.maximumBytes = max(1, maximumBytes)
    }

    mutating func image(from data: Data, make: (Data) -> Data? = ArtworkThumbnail.make) -> Data? {
        guard !data.isEmpty, data.count <= 16 * 1024 * 1024 else { return nil }
        let key = SHA256.hash(data: data)
        if let cached = entries[key] { return cached }
        guard let image = make(data) else { return nil }
        guard image.count <= maximumBytes else { return image }
        // A small generation cache avoids retaining album originals or an unbounded key set.
        if entries.count >= maximumEntries || bytes + image.count > maximumBytes {
            entries.removeAll(keepingCapacity: true)
            bytes = 0
        }
        entries[key] = image
        bytes += image.count
        return image
    }
}

enum ArtworkThumbnail {
    static let maximumPixelSize = 256
    static func make(from data: Data) -> Data? {
        guard !data.isEmpty, data.count <= 16 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 32_768, height <= 32_768,
              Int64(width) * Int64(height) <= 100_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
