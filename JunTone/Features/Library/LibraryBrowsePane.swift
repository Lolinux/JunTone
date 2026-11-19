import SwiftUI

enum LibraryBrowsePage: Hashable {
    case albums, artists, artist(LibraryArtistID)

    var title: String { self == .albums ? "专辑" : "艺术家" }
}

enum LibraryBrowseDetail: Equatable {
    case artist(LibraryArtistID)
    case songs(LibraryArtistID)
    case album(LibraryAlbumID, from: LibraryArtistID?)
}

struct LibraryBrowsePane: View {
    let catalog: LibraryCatalog?
    let page: LibraryBrowsePage
    let openAlbum: (LibraryAlbumID) -> Void
    let openArtist: (LibraryArtistID) -> Void
    let openSongs: (LibraryArtistID) -> Void
    let back: () -> Void
    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 8) {
                    if case .artist = page {
                        Button("艺术家", systemImage: "chevron.left", action: back).buttonStyle(.borderless)
                    }
                    Text(title).font(.title2.weight(.semibold)).lineLimit(1)
                }
                Spacer()
                if case .artist(let id) = page {
                    Button("查看歌曲", systemImage: "music.note.list") { openSongs(id) }
                        .disabled(catalog?.artist(id) == nil)
                }
            }.padding(20)
            HStack {
                TextField(page == .artists ? "筛选艺术家" : "筛选专辑", text: $query)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 320).help("支持拼音及首字母")
                Spacer()
            }.padding(.horizontal, 20).padding(.bottom, 12)
            Divider()
            if let catalog { entries(catalog) }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
    }

    private var title: String {
        if case .artist(let id) = page { return catalog?.artist(id)?.name ?? page.title }
        return page.title
    }

    @ViewBuilder private func entries(_ catalog: LibraryCatalog) -> some View {
        switch page {
        case .artists:
            let search = LibraryNameQuery(query)
            let values = catalog.artists.filter { $0.matches(search) }
            if values.isEmpty { empty("没有艺术家") }
            else {
                List(values) { artist in
                    Button { openArtist(artist.id) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle").font(.title2).foregroundStyle(.secondary)
                                .frame(width: 38).accessibilityHidden(true)
                            Text(artist.name).lineLimit(1)
                            Spacer()
                            Text("\(artist.tracks.count) 首").foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        case .albums:
            albumEntries(catalog.albums)
        case .artist(let id):
            albumEntries(catalog.artist(id)?.albums.compactMap(catalog.album).sorted {
                let title = $0.title.localizedStandardCompare($1.title)
                if title != .orderedSame { return title == .orderedAscending }
                return ($0.artist ?? "") < ($1.artist ?? "")
            } ?? [])
        }
    }

    @ViewBuilder private func albumEntries(_ all: [LibraryCatalog.Album]) -> some View {
        let search = LibraryNameQuery(query)
        let albums = all.filter { $0.matches(search) }
        if albums.isEmpty { empty("没有专辑") }
        else { List(albums) { album in LibraryAlbumButton(album: album) { openAlbum(album.id) } } }
    }

    private func empty(_ label: String) -> some View {
        ContentUnavailableView(LibraryNameQuery(query).isEmpty ? label : "没有匹配的结果", systemImage: "magnifyingglass")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct LibraryAlbumFilter: View {
    let catalog: LibraryCatalog
    @Binding var selection: LibraryAlbumSelection
    @State private var isOpen = false
    @State private var query = ""
    private let missingLabel = "无专辑信息"

    private var title: String {
        switch selection {
        case .all: "专辑"
        case .missing: missingLabel
        case .album(let id): catalog.album(id)?.title ?? "专辑"
        }
    }

    var body: some View {
        Button {
            query = ""
            isOpen = true
        } label: {
            Label(title, systemImage: "line.3.horizontal.decrease")
                .lineLimit(1).frame(maxWidth: 132)
        }
        .help("按专辑筛选").accessibilityIdentifier("album-filter")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("查找专辑", text: $query).textFieldStyle(.roundedBorder).help("支持拼音及首字母")
                    .padding(.horizontal, 12).padding(.top, 12)
                Button("全部专辑") { select(.all) }.buttonStyle(.borderless).padding(.horizontal, 12)
                Button { select(.missing) } label: {
                    HStack {
                        Text(missingLabel)
                        Spacer()
                        if selection == .missing { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                        Text("\(catalog.tracksWithoutAlbum.count) 首").foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.horizontal, 12)
                Divider()
                let search = LibraryNameQuery(query)
                let results = catalog.albums.filter { $0.matches(search) }
                if results.isEmpty {
                    ContentUnavailableView(search.isEmpty ? "没有专辑" : "没有匹配的专辑", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(results) { album in
                                LibraryAlbumButton(album: album, selected: selection == .album(album.id)) { select(.album(album.id)) }
                                    .padding(.horizontal, 12).padding(.vertical, 4)
                            }
                        }.padding(.vertical, 4)
                    }
                }
            }.frame(width: 300, height: 330)
        }
    }

    private func select(_ value: LibraryAlbumSelection) { selection = value; isOpen = false }
}

private struct LibraryAlbumButton: View {
    let album: LibraryCatalog.Album
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AlbumArtwork(data: album.artwork, size: 36).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.title).fontWeight(.medium).lineLimit(1)
                    Text(album.artist ?? "未知艺术家").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                Text("\(album.tracks.count) 首").foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
