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
    @Environment(\.interfaceStyle) private var style
    let catalog: LibraryCatalog?
    let page: LibraryBrowsePage
    let openAlbum: (LibraryAlbumID) -> Void
    let openArtist: (LibraryArtistID) -> Void
    let openSongs: (LibraryArtistID) -> Void
    let back: () -> Void
    @Binding var query: String
    @AppStorage("library.albumPresentation") private var presentation: AlbumPresentation = .wall

    private enum AlbumPresentation: String { case wall, list }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 8) {
                    if case .artist = page {
                        Button("艺术家", systemImage: "chevron.left", action: back).buttonStyle(.borderless)
                    }
                    Text(title).font(style.heading).lineLimit(1)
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
                if page != .artists {
                    Picker("专辑视图", selection: $presentation) {
                        Label("专辑墙", systemImage: "square.grid.2x2")
                            .tag(AlbumPresentation.wall).help("专辑墙")
                        Label("列表", systemImage: "list.bullet")
                            .tag(AlbumPresentation.list).help("列表")
                    }
                    .labelsHidden().labelStyle(.iconOnly).pickerStyle(.segmented)
                    .fixedSize().accessibilityLabel("专辑视图")
                }
            }.padding(.horizontal, 20).padding(.bottom, 12)
            Divider()
            if let catalog { entries(catalog).environment(\.defaultMinListRowHeight, style.rowHeight) }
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
            albumEntries(catalog.browsableAlbums(artist: nil, query: query))
        case .artist(let id):
            albumEntries(catalog.browsableAlbums(artist: id, query: query))
        }
    }

    @ViewBuilder private func albumEntries(_ albums: [LibraryCatalog.Album]) -> some View {
        if albums.isEmpty {
            empty("没有专辑")
        } else if presentation == .wall {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 144), spacing: 20)], alignment: .leading, spacing: 24) {
                    ForEach(albums) { album in
                        AlbumCoverButton(album: album) { openAlbum(album.id) }
                    }
                }.padding(20)
            }.accessibilityIdentifier("album-wall")
        } else {
            List(albums) { album in LibraryAlbumButton(album: album) { openAlbum(album.id) } }
                .accessibilityIdentifier("album-list")
        }
    }

    private func empty(_ label: String) -> some View {
        ContentUnavailableView(LibraryNameQuery(query).isEmpty ? label : "没有匹配的结果", systemImage: "magnifyingglass")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct AlbumCoverButton: View {
    let album: LibraryCatalog.Album
    let action: () -> Void
    @Environment(\.interfaceStyle) private var style
    @State private var hovering = false

    var body: some View {
        let artist = album.artist ?? "未知艺术家"
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.aspectRatio(1, contentMode: .fit)
                    .overlay {
                        GeometryReader { geometry in
                            AlbumArtwork(data: album.artwork, size: geometry.size.width)
                        }
                    }
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(hovering ? Color.accentColor : Color.primary.opacity(0.09),
                                          lineWidth: hovering ? 2 : 1)
                    }
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                Text(album.title).font(style.body.weight(.semibold)).lineLimit(1).padding(.top, 10)
                HStack(spacing: 6) {
                    Text(artist).lineLimit(1)
                    Spacer(minLength: 0)
                    Text("\(album.tracks.count) 首").monospacedDigit().fixedSize()
                }.font(style.caption).foregroundStyle(.secondary).padding(.top, 3)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(album.title) · \(artist)")
        .accessibilityLabel("\(album.title)，\(artist)，\(album.tracks.count) 首")
        .accessibilityHint("查看专辑歌曲")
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
