import SwiftUI

enum MusicDestination: Hashable { case library, albums, artists, recent, playlist(String) }

struct PlaylistSidebar: View {
    let workspace: MusicWorkspace
    @Binding var selection: MusicDestination?
    let create: () -> Void
    let rename: (SavedPlaylist) -> Void
    let delete: (SavedPlaylist) -> Void
    @State private var targetedPlaylist: String?

    var body: some View {
        List(selection: $selection) {
            Section("音乐库") {
                Label("全部音乐", systemImage: "music.note.house").tag(MusicDestination.library)
                Label("专辑", systemImage: "square.stack").tag(MusicDestination.albums)
                Label("艺术家", systemImage: "music.mic").tag(MusicDestination.artists)
                Label("最近播放", systemImage: "clock").tag(MusicDestination.recent)
            }
            Section("播放列表") {
                ForEach(workspace.playlists.playlists) { playlist in
                    Label(playlist.name, systemImage: "music.note.list")
                        .lineLimit(1).help(playlist.name).tag(MusicDestination.playlist(playlist.id))
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        .contextMenu {
                            PlaylistActionItems(playlist: playlist, workspace: workspace,
                                                rename: { rename(playlist) }, delete: { delete(playlist) })
                        }
                        .listRowBackground(targetedPlaylist == playlist.id ? Color.accentColor.opacity(0.16) : nil)
                        .onDrop(of: [LibraryQueueDrag.contentType], isTargeted: Binding(get: { targetedPlaylist == playlist.id }, set: { hovering in
                            if hovering { targetedPlaylist = playlist.id }
                            else if targetedPlaylist == playlist.id { targetedPlaylist = nil }
                        })) { providers in
                            PlaylistLibraryDrop.receive(providers, into: playlist, model: workspace.playlists) { workspace.library.library }
                        }
                }
            }
        }
        .listStyle(.sidebar)
        .font(workspace.appearance.value.interface.body)
        .safeAreaInset(edge: .bottom) {
            Group {
                if workspace.playlists.isLoaded {
                    Button(action: create) { Label("新建播放列表", systemImage: "plus") }
                } else {
                    Button("重新读取播放列表", systemImage: "arrow.clockwise") { workspace.playlists.restoreIfNeeded() }
                }
            }.buttonStyle(.borderless).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .disabled(workspace.playlists.isWorking)
        }
        .frame(minWidth: 160, idealWidth: workspace.layout.value.sidebarWidth, maxWidth: 280)
        .navigationSplitViewColumnWidth(min: 160, ideal: workspace.layout.value.sidebarWidth, max: 280)
        .background(NativeSidebarLayoutObserver(layout: workspace.layout).frame(width: 0, height: 0))
        .accessibilityIdentifier("music-navigation")
    }
}

struct PlaylistNameSheet: View {
    let title: String
    let initialName: String
    let existingNames: [String]
    let save: (String) -> Void
    @State private var name = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.headline)
            TextField("播放列表名称", text: $name).focused($focused)
                .textFieldStyle(.roundedBorder).onSubmit { submit() }
                .accessibilityLabel("播放列表名称")
            if let issue, !name.isEmpty { Text(issue).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { submit() }.keyboardShortcut(.defaultAction)
                    .disabled(issue != nil)
            }
        }.padding(24).frame(width: 360)
        .onAppear { name = initialName; focused = true }
    }
    private var issue: String? {
        do { _ = try SavedPlaylist.uniqueName(name, existing: existingNames); return nil }
        catch { return (error as? PlaylistError)?.errorDescription ?? "名称无效" }
    }
    private func submit() {
        guard let value = try? SavedPlaylist.uniqueName(name, existing: existingNames) else { return }
        save(value)
        dismiss()
    }
}

/// Library drags contain the complete ordered selection in every provider.
/// Merge distinct payloads too, and validate against the current library after
/// asynchronous loading, not the snapshot at drag start.
@MainActor
enum PlaylistLibraryDrop {
    static func tracks(_ data: [Data], in library: MusicLibrarySnapshot) -> [LibraryTrack]? {
        var result: [LibraryTrack] = [], seen: Set<String> = []
        for data in data {
            guard let drag = try? LibraryQueueDrag.decode(data), let tracks = drag.tracks(in: library) else { return nil }
            result.append(contentsOf: tracks.filter { seen.insert($0.id).inserted })
        }
        return result.isEmpty ? nil : result
    }

    static func receive(_ providers: [NSItemProvider], into playlist: SavedPlaylist, model: PlaylistModel,
                        library: @escaping @MainActor () -> MusicLibrarySnapshot) -> Bool {
        AppLog.library.debug("Playlist drop received; providers=\(providers.count)")
        guard !providers.isEmpty, !model.isWorking else { return false }
        Task {
            do {
                var data: [Data] = []
                for provider in providers {
                    let value: Data = try await withCheckedThrowingContinuation { continuation in
                        provider.loadDataRepresentation(forTypeIdentifier: LibraryQueueDrag.typeIdentifier) { data, error in
                            if let error { continuation.resume(throwing: error) }
                            else if let data { continuation.resume(returning: data) }
                            else { continuation.resume(throwing: PlaylistError.invalidItems) }
                        }
                    }
                    data.append(value)
                }
                let current = library()
                guard model.playlist(playlist.id)?.revision == playlist.revision,
                      let tracks = tracks(data, in: current), !model.isWorking else { throw PlaylistError.stale }
                model.insert(tracks.map { PlaylistItem.capture($0, in: current) }, into: playlist)
            } catch {
                model.reportIssue("无法添加歌曲，列表或音乐库已变化，请重新拖入。")
                AppLog.persistence.error("Playlist library drop rejected")
            }
        }
        return true
    }
}
