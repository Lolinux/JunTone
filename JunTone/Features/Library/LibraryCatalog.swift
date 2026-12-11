import Foundation

struct LibraryAlbumID: Hashable, Sendable {
    let title: String
    let artist: String?

    init?(metadata: TrackMetadata) {
        guard let album = metadata.album else { return nil }
        title = Self.key(album)
        artist = (metadata.albumArtist ?? metadata.artist).map(Self.key)
    }

    static func key(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }
}

struct LibraryArtistID: Hashable, Sendable {
    let name: String?
}

enum LibraryAlbumSelection: Equatable, Sendable {
    case all, missing, album(LibraryAlbumID)

    var albumID: LibraryAlbumID? {
        if case .album(let id) = self { return id }
        return nil
    }
}

struct LibraryCatalog: Sendable {
    struct Album: Identifiable, Sendable {
        let id: LibraryAlbumID
        let title: String
        let artist: String?
        var artwork: Data?
        var tracks: Set<String> = []
        private let titleKey: RomanizedSearchKey
        private let artistKey: RomanizedSearchKey?

        init(id: LibraryAlbumID, title: String, artist: String?, artwork: Data?) {
            self.id = id
            self.title = title
            self.artist = artist
            self.artwork = artwork
            titleKey = RomanizedSearchKey(title)
            artistKey = artist.map(RomanizedSearchKey.init)
        }

        func matches(_ query: LibraryNameQuery) -> Bool {
            if query.matches(title, key: titleKey) { return true }
            guard let artist, let artistKey else { return false }
            return query.matches(artist, key: artistKey)
        }
    }

    struct Artist: Identifiable, Sendable {
        let id: LibraryArtistID
        let name: String
        var tracks: Set<String> = []
        var albums: Set<LibraryAlbumID> = []
        private let nameKey: RomanizedSearchKey

        init(id: LibraryArtistID, name: String) {
            self.id = id
            self.name = name
            nameKey = RomanizedSearchKey(name)
        }

        func matches(_ query: LibraryNameQuery) -> Bool { query.matches(name, key: nameKey) }
    }

    private(set) var albums: [Album] = []
    private(set) var artists: [Artist] = []
    private(set) var tracksWithoutAlbum: Set<String> = []
    private var albumPositions: [LibraryAlbumID: Int] = [:]
    private var artistPositions: [LibraryArtistID: Int] = [:]

    func album(_ id: LibraryAlbumID) -> Album? { albumPositions[id].map { albums[$0] } }
    func artist(_ id: LibraryArtistID) -> Artist? { artistPositions[id].map { artists[$0] } }

    func browsableAlbums(artist id: LibraryArtistID?, query: String) -> [Album] {
        let search = LibraryNameQuery(query)
        if let id {
            guard let membership = artist(id)?.albums else { return [] }
            return albums.filter { membership.contains($0.id) && $0.matches(search) }
        }
        return search.isEmpty ? albums : albums.filter { $0.matches(search) }
    }

    func trackIDs(for selection: LibraryAlbumSelection) -> Set<String>? {
        switch selection {
        case .all: nil
        case .missing: tracksWithoutAlbum
        case .album(let id): album(id)?.tracks ?? []
        }
    }

    init(_ library: MusicLibrarySnapshot, source: String?) throws {
        var albumGroups: [LibraryAlbumID: Album] = [:]
        var artistGroups: [LibraryArtistID: Artist] = [:]
        for track in library.tracks {
            try Task.checkCancellation()
            guard !library.excludedIDs.contains(track.id), source == nil || track.sourceID == source else { continue }
            let metadata = library.metadata[track.id] ?? TrackMetadata()
            let artist = metadata.artist ?? metadata.albumArtist
            let artistID = LibraryArtistID(name: artist.map(LibraryAlbumID.key))
            artistGroups[artistID, default: Artist(id: artistID, name: artist ?? "未知艺术家")].tracks.insert(track.id)
            if let id = LibraryAlbumID(metadata: metadata), let title = metadata.album {
                albumGroups[id, default: Album(id: id, title: title, artist: metadata.albumArtist ?? metadata.artist,
                                               artwork: metadata.artwork)].tracks.insert(track.id)
                if albumGroups[id]?.artwork == nil { albumGroups[id]?.artwork = metadata.artwork }
                artistGroups[artistID]?.albums.insert(id)
            } else {
                tracksWithoutAlbum.insert(track.id)
            }
        }
        albums = albumGroups.values.sorted { lhs, rhs in
            let title = lhs.title.localizedStandardCompare(rhs.title)
            if title != .orderedSame { return title == .orderedAscending }
            let artist = (lhs.artist ?? "").localizedStandardCompare(rhs.artist ?? "")
            if artist != .orderedSame { return artist == .orderedAscending }
            if lhs.id.title != rhs.id.title { return lhs.id.title < rhs.id.title }
            return (lhs.id.artist ?? "") < (rhs.id.artist ?? "")
        }
        artists = artistGroups.values.sorted {
            let name = $0.name.localizedStandardCompare($1.name)
            if name != .orderedSame { return name == .orderedAscending }
            return ($0.id.name ?? "") < ($1.id.name ?? "")
        }
        albumPositions = Dictionary(uniqueKeysWithValues: albums.enumerated().map { ($1.id, $0) })
        artistPositions = Dictionary(uniqueKeysWithValues: artists.enumerated().map { ($1.id, $0) })
        try Task.checkCancellation()
    }
}

actor LibraryCatalogBuilder {
    func build(_ library: MusicLibrarySnapshot, source: String?) throws -> LibraryCatalog {
        try LibraryCatalog(library, source: source)
    }
}
