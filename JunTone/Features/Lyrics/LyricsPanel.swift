import SwiftUI
import UniformTypeIdentifiers

struct LyricsPanel: View {
    let model: LyricsModel
    let playback: PlaybackModel
    let appearance: AppearanceModel
    let onlineSettings: OnlineLyricsSettings
    let onlineService: OnlineLyricsService
    let close: () -> Void
    @Environment(\.openSettings) private var openSettings
    private var style: LyricStyle { appearance.value.lyrics }
    @State private var isChoosing = false
    @State private var picker: PickerTarget = .folder
    @State private var followsPlayback = true
    @State private var editor: LyricEditorContext?
    @State private var onlineSearch: OnlineLyricsSearchContext?
    @State private var restoreTarget: LyricsRequest?
    private enum PickerTarget { case folder, file(String) }
    private var active: Int? { model.result.document?.displayID(at: playback.snapshot.position, hideBlanks: style.hideBlanks) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("歌词").font(.headline)
                    if let request = model.request { Text(request.title).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                options
                Button("关闭歌词", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("关闭歌词")
            }.padding(16)
            Divider()
            if model.isLoading {
                VStack(spacing: 10) { ProgressView(); Text("正在查找歌词…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let document = model.result.document { lines(document) }
            else if !model.result.candidates.isEmpty { candidates }
            else { emptyState }
            if let error = model.result.error {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            if let source = model.result.source {
                Divider()
                HStack {
                    Text(source + (model.result.document?.isTimed == false ? " · 无时间轴" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if !followsPlayback && active != nil {
                        Button("回到当前行", systemImage: "location.fill") { followsPlayback = true }
                            .font(.caption).buttonStyle(.borderless)
                    }
                }.padding(12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: pickerIsFolder ? [.folder] : [UTType(filenameExtension: "lrc") ?? .data]) { result in
            switch result {
            case .success(let url):
                switch picker {
                case .folder: model.perform(.folder(url))
                case .file(let id): model.perform(.associate(id, url))
                }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { model.reportImportError() }
            }
        }
        .onChange(of: model.documentRevision) { followsPlayback = true }
        .sheet(item: $editor) { context in
            LyricEditor(context: context, model: model, playback: playback)
        }
        .sheet(item: $onlineSearch) { context in
            OnlineLyricsPanel(context: context, model: model, playback: playback,
                              settings: onlineSettings, service: onlineService)
        }
        .alert("恢复原版歌词？", isPresented: Binding(
            get: { restoreTarget != nil }, set: { if !$0 { restoreTarget = nil } }
        ), presenting: restoreTarget) { target in
            Button("取消", role: .cancel) {}
            Button("恢复原版") { model.perform(.restoreOriginal(target.track.id)) }
        } message: { target in
            Text("《\(target.title)》将重新使用先前的歌词。已保存的 LRC 文件会保留。")
        }
    }

    private var candidates: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("找到多个版本").font(.headline)
            Text("选择与这首歌曲对应的歌词，下次会自动使用。").font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.result.candidates) { candidate in
                        Button {
                            if let request = model.request { model.perform(.candidate(request.track.id, candidate.relativePath)) }
                        } label: {
                            Label(candidate.relativePath, systemImage: "doc.text")
                                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                        }.buttonStyle(.bordered).lineLimit(3)
                    }
                }
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "text.alignleft").font(.system(size: 28)).foregroundStyle(.tertiary)
            Text(model.request == nil ? "选择歌曲，查看歌词" : model.result.error == nil ? "暂无歌词" : "歌词暂不可用").font(.headline)
            if model.request != nil {
                HStack {
                    Button("新建歌词", action: newLyrics).buttonStyle(.borderedProminent)
                    Button("选择文件…") { chooseFile() }
                }
                Button("搜索在线歌词…", action: startOnlineSearch).buttonStyle(.borderless)
            } else { Button("设置歌词文件夹…") { picker = .folder; isChoosing = true } }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var pickerIsFolder: Bool { if case .folder = picker { true } else { false } }
    private func chooseFile() {
        guard let request = model.request else { return }
        picker = .file(request.track.id); isChoosing = true
    }
    private func newLyrics() {
        guard let request = model.request else { return }
        editor = LyricEditorContext(trackID: request.track.id, title: request.title, source: nil, document: nil)
    }
    private func startOnlineSearch() {
        guard let request = model.request else { return }
        let duration = playback.selectedTrack?.id == request.track.id ? playback.snapshot.duration : 0
        onlineSearch = OnlineLyricsSearchContext(request: request, original: model.result.document,
                                               source: model.result.source, duration: duration)
    }

    private func exportOnline(_ request: LyricsRequest) {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSSavePanel()
        panel.title = "导出 LRC"
        panel.allowedContentTypes = [UTType(filenameExtension: "lrc") ?? .plainText]
        panel.nameFieldStringValue = request.title.replacingOccurrences(of: "/", with: "-") + " - 在线歌词.lrc"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let destination = panel.url else { return }
            model.perform(.exportOnline(request.track.id, destination))
        }
    }
    private var options: some View {
        Menu {
            Button("搜索在线歌词…", systemImage: "magnifyingglass", action: startOnlineSearch)
                .disabled(model.request == nil)
            if let request = model.request, let document = model.result.document {
                Button("编辑歌词…", systemImage: "square.and.pencil") {
                    editor = LyricEditorContext(trackID: request.track.id, title: request.title,
                                                source: model.result.source, document: document)
                }
            }
            if model.request != nil {
                Button("新建歌词…", systemImage: "doc.badge.plus", action: newLyrics)
            }
            if (model.result.hasEdit || model.result.hasOnline), let request = model.request {
                Button("恢复原版…", systemImage: "arrow.uturn.backward") { restoreTarget = request }
            }
            if model.result.hasSavedOnline, let request = model.request {
                Button("导出 LRC…", systemImage: "square.and.arrow.up") { exportOnline(request) }
            }
            Button("歌词样式…", systemImage: "textformat") {
                appearance.page = .lyrics
                openSettings()
            }
            Divider()
            Button("选择歌词文件…") { chooseFile() }.disabled(model.request == nil)
            if !model.result.hasEdit, !model.result.hasOnline, model.result.hasManual, let request = model.request {
                Button("移除歌词关联") { model.perform(.clearAssociation(request.track.id)) }
            }
            Divider()
            if let name = model.result.folderName { Text("歌词文件夹：\(name)") }
            Button(model.result.folderName == nil ? "设置歌词文件夹…" : "更换或重新授权歌词文件夹…") { picker = .folder; isChoosing = true }
            if model.result.folderName != nil { Button("移除歌词文件夹") { model.perform(.folder(nil)) } }
            Divider()
            Button("重新查找歌词") { model.perform(.refresh) }
        } label: { Label("歌词选项", systemImage: "ellipsis").labelStyle(.iconOnly) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("歌词选项").disabled(model.isLoading)
    }
    @ViewBuilder private func lines(_ document: LyricsDocument) -> some View {
        let visible = document.displayLines(hideBlanks: style.hideBlanks)
        let current = active
        if visible.isEmpty {
            ContentUnavailableView("暂无歌词正文", systemImage: "text.alignleft")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: CGFloat(style.spacing)) {
                        ForEach(visible) { line in
                            let label = LyricLineLabel(text: line.text, style: style, current: current == line.id)
                            Group {
                                if let time = line.time, playback.canSeek {
                                    Button { playback.seek(to: time) } label: { label }
                                        .buttonStyle(.plain)
                                        .help("跳转到 \(PlaybackControls.time(time))")
                                } else {
                                    label
                                }
                            }
                            .accessibilityLabel(line.text.isEmpty ? "间奏" : line.text)
                            .accessibilityValue(current == line.id ? "当前歌词" : "")
                            .id(line.id)
                        }
                    }.padding(24)
                }
                .onScrollPhaseChange { _, phase in if phase == .interacting { followsPlayback = false } }
                .onChange(of: current, initial: true) {
                    if followsPlayback, let current {
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(current, anchor: .center) }
                    }
                }
                .onChange(of: followsPlayback) {
                    if followsPlayback, let current { proxy.scrollTo(current, anchor: .center) }
                }
                .onChange(of: style) {
                    if followsPlayback, let current { proxy.scrollTo(current, anchor: .center) }
                }
            }
        }
    }
}
