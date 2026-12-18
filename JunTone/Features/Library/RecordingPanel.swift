import SwiftUI

struct RecordingPanel: View {
    let context: RecordingContext
    let settings: RecordingSettings
    let save: (SongSupplement) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var configuring = false
    @State private var matches: [RecordingMatch] = []
    @State private var selected: RecordingMatch?
    @State private var selection = RecordingSelection()
    @State private var image: Data?
    @State private var preview: Data?
    @State private var queryID: UUID?
    @State private var imageID: UUID?
    @State private var message = ""
    @State private var imageMessage = ""
    @State private var saveError = ""
    @State private var saving = false

    init(context: RecordingContext, settings: RecordingSettings,
         save: @escaping (SongSupplement) async throws -> Void) {
        self.context = context
        self.settings = settings
        self.save = save
        _title = State(initialValue: context.title)
        _artist = State(initialValue: context.artist ?? "")
    }

    private var canSearch: Bool {
        settings.value.enabled && queryID == nil && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            HStack(spacing: 16) {
                if let selected {
                    results.frame(width: 254)
                    Divider()
                    comparison(selected)
                } else {
                    placeholder
                }
            }.frame(height: 340)
            Divider()
            HStack {
                Text(saveError.isEmpty ? "只更新钧天曲库，原始音频文件保持不变。" : saveError)
                    .font(.caption).foregroundStyle(saveError.isEmpty ? Color.secondary : Color.red)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(saving ? "正在保存…" : selection.count == 0 ? "保存到曲库" : "保存 \(selection.count) 项") {
                    commit()
                }.buttonStyle(.borderedProminent).disabled(selection.count == 0 || selected == nil)
            }
        }
        .disabled(saving)
        .padding(20).frame(width: 772)
        .interactiveDismissDisabled(saving)
        .onChange(of: settings.value) { clear() }
        .onChange(of: title) { clear() }
        .onChange(of: artist) { clear() }
        .task(id: queryID) { if let id = queryID { await search(id) } }
        .task(id: imageID) { if let id = imageID, let match = selected { await loadImage(match, id: id) } }
        .sheet(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
            VStack {
                AlbumArtwork(data: preview, size: 256)
                Button("关闭") { preview = nil }.keyboardShortcut(.cancelAction)
            }.padding()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("查找歌曲资料").font(.title3.bold())
                Spacer()
                Button("服务设置", systemImage: "gearshape") { configuring = true }
                    .popover(isPresented: $configuring) {
                        Form { RecordingSourceSettings(settings: settings) }
                            .formStyle(.grouped).frame(width: 460, height: 340)
                    }
            }
            Text([context.title, context.artist, context.duration.map(PlaybackControls.time)].compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(.secondary).lineLimit(1)
            HStack {
                TextField("歌名", text: $title)
                TextField("艺术家", text: $artist).frame(width: 220)
                Button("搜索", systemImage: "magnifyingglass") { startSearch() }.disabled(!canSearch)
            }
            .textFieldStyle(.roundedBorder).onSubmit { if canSearch { startSearch() } }
            if settings.value.enabled {
                Text("歌曲资料来自 \(RecordingPreferences.endpoint(settings.value.music)?.host() ?? "自定义服务")，封面来自 \(RecordingPreferences.endpoint(settings.value.covers)?.host() ?? "自定义服务")")
                    .lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var placeholder: some View {
        VStack(spacing: 12) {
            if !settings.value.enabled {
                Text("在线查找已关闭").font(.headline)
                Text("点击「搜索」时发送歌名和艺术家，预览封面时发送专辑编号。").foregroundStyle(.secondary)
                Button("设置在线服务…") { configuring = true }
            } else if queryID != nil {
                ProgressView("正在查找歌曲资料…")
            } else {
                Text(message.isEmpty ? "核对歌名和艺术家后，点击「搜索」。" : message)
                    .foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity)
    }

    private var results: some View {
        VStack(alignment: .leading) {
            Text("搜索结果 · \(matches.count) 个版本").font(.headline)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(matches) { match in
                        Button { select(match) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(match.title).fontWeight(.semibold).lineLimit(1)
                                    Spacer()
                                    Text(match.duration.map(PlaybackControls.time) ?? "—").monospacedDigit()
                                }
                                Text(match.artist.isEmpty ? "未知艺术家" : match.artist).lineLimit(1)
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(match.album).lineLimit(2).help(match.album)
                                    Spacer(minLength: 0)
                                    if let year = match.year { Text(String(year)).fixedSize() }
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                            .background(selected?.id == match.id ? Color.accentColor.opacity(0.22) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected?.id == match.id ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func comparison(_ match: RecordingMatch) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("选择要保存的资料").font(.headline)
            Text(match.comparisonHint)
                .foregroundStyle(match.warnings.isEmpty ? Color.secondary : Color.orange).font(.caption)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("项目").frame(width: 94, alignment: .leading)
                    Text("当前资料").frame(width: 150, alignment: .leading)
                    Text("查找结果").frame(width: 150, alignment: .leading)
                }.font(.caption).foregroundStyle(.secondary)
                Divider()
                GridRow {
                    Toggle("专辑", isOn: $selection.album).disabled(match.album == context.album)
                    albumLabel(context.album)
                    albumLabel(match.album)
                }
                Divider()
                GridRow {
                    Toggle("发行年份", isOn: $selection.year).disabled(match.year == nil || match.year == context.year)
                    Text(context.year.map(String.init) ?? "—")
                    Text(match.year.map(String.init) ?? "—")
                }
                Divider()
                GridRow {
                    Toggle("封面", isOn: $selection.artwork).disabled(image == nil || image == context.artwork)
                    cover(context.artwork)
                    if imageID != nil {
                        ProgressView().controlSize(.small)
                    } else if image != nil {
                        cover(image)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(imageMessage).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Button("重试") { imageID = UUID() }.controlSize(.small)
                        }.frame(width: 140, alignment: .leading)
                    }
                }
            }.toggleStyle(.checkbox)
            Spacer(minLength: 0)
            Text("已有资料需手动勾选才会替换，保存后可恢复。").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func albumLabel(_ album: String?) -> some View {
        Text(album ?? "—").lineLimit(2).frame(width: 150, alignment: .leading).help(album ?? "未填写")
    }

    private func cover(_ data: Data?) -> some View {
        Button { preview = data } label: { AlbumArtwork(data: data, size: 90) }
            .buttonStyle(.plain).disabled(data == nil).help("放大封面")
    }

    private func clear() {
        queryID = nil
        imageID = nil
        selected = nil
        matches = []
        selection = RecordingSelection()
        message = ""
        saveError = ""
        image = nil
    }

    private func startSearch() {
        clear()
        queryID = UUID()
    }

    private func search(_ id: UUID) async {
        let preferences = settings.value
        do {
            let items = try await settings.service.search(title, artist: artist, context: context, preferences: preferences)
            guard !Task.isCancelled, queryID == id, settings.value == preferences else { return }
            matches = items
            if let first = matches.first { select(first) }
            else { message = "未找到正式发行的版本。试试简化歌名或清空艺术家。" }
        } catch {
            guard !Task.isCancelled, queryID == id else { return }
            message = error.localizedDescription
        }
        queryID = nil
    }

    private func select(_ item: RecordingMatch) {
        guard selected?.id != item.id else { return }
        selected = item
        saveError = ""
        selection = .suggested(for: item, context: context, hasCover: false)
        image = nil
        imageMessage = ""
        imageID = UUID()
    }

    private func loadImage(_ item: RecordingMatch, id: UUID) async {
        let preferences = settings.value
        do {
            try await Task.sleep(for: .milliseconds(250))
            let data = try await settings.service.artwork(item.group, preferences: preferences)
            guard !Task.isCancelled, id == imageID, preferences == settings.value else { return }
            image = data
            selection.artwork = RecordingSelection.suggested(for: item, context: context, hasCover: true).artwork
        } catch {
            guard !Task.isCancelled, id == imageID else { return }
            imageMessage = error.localizedDescription
        }
        imageID = nil
    }

    private func commit() {
        guard let selected, selection.count > 0, !saving else { return }
        let value = selection.merging(selected, artwork: image, into: context.supplement)
        saving = true
        Task {
            defer { saving = false }
            do { try await save(value); dismiss() }
            catch { saveError = error.localizedDescription }
        }
    }
}
