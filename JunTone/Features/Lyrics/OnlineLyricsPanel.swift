import SwiftUI

struct OnlineLyricsSearchContext: Identifiable {
    let id = UUID()
    let request: LyricsRequest
    let original: LyricsDocument?
    let source: String?
    let duration: TimeInterval
}

struct OnlineLyricsSourceSettings: View {
    @Bindable var settings: OnlineLyricsSettings
    @State private var address = ""

    private var validAddress: Bool { OnlineLyricsPreferences.searchEndpoint(address) != nil }

    var body: some View {
        Toggle("允许在线搜索", isOn: $settings.value.enabled)
        Picker("歌词服务", selection: $settings.value.source) {
            Text("LRCLIB").tag(OnlineLyricsPreferences.Source.lrclib)
            Text("自定义服务").tag(OnlineLyricsPreferences.Source.custom)
        }
        if settings.value.source == .custom {
            HStack {
                TextField("API 地址", text: $address, prompt: Text("https://lyrics.example.com"))
                    .onSubmit(saveAddress)
                Button("保存地址", action: saveAddress)
                    .disabled(!validAddress || address.trimmingCharacters(in: .whitespacesAndNewlines) == settings.value.customAddress)
            }
            if !address.isEmpty && !validAddress {
                Text("请输入 HTTPS 地址。本机可使用 HTTP。").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("服务需提供与 LRCLIB 兼容的 /api/search 接口。").font(.caption).foregroundStyle(.secondary)
            }
        } else {
            LabeledContent("API 地址", value: OnlineLyricsPreferences.builtInAddress)
        }
        Text("点击「搜索」时，歌曲名和艺术家会发送给所选服务。")
            .font(.caption).foregroundStyle(.secondary)
            .onAppear { address = settings.value.customAddress }
            .onChange(of: settings.value.customAddress) { _, value in address = value }
    }

    private func saveAddress() {
        guard validAddress else { return }
        settings.value.customAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct OnlineLyricsPanel: View {
    private enum Preview: String, Hashable { case candidate = "候选歌词", current = "现用歌词" }

    let context: OnlineLyricsSearchContext
    let model: LyricsModel
    let playback: PlaybackModel
    let settings: OnlineLyricsSettings
    let service: OnlineLyricsService

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var matches: [OnlineLyricMatch] = []
    @State private var selected: Int?
    @State private var preview = Preview.candidate
    @State private var task: Task<Void, Never>?
    @State private var requestID: UUID?
    @State private var searched = false
    @State private var saving = false
    @State private var error: String?
    @State private var showsSettings = false

    init(context: OnlineLyricsSearchContext, model: LyricsModel, playback: PlaybackModel,
         settings: OnlineLyricsSettings, service: OnlineLyricsService) {
        self.context = context
        self.model = model
        self.playback = playback
        self.settings = settings
        self.service = service
        _title = State(initialValue: context.request.title)
        _artist = State(initialValue: context.request.artist ?? "")
    }

    private var match: OnlineLyricMatch? { matches.first { $0.id == selected } }
    private var stillPlayingThisTrack: Bool { playback.selectedTrack?.id == context.request.track.id }
    private var canSearch: Bool {
        settings.value.enabled && settings.value.endpoint != nil && requestID == nil &&
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            results
            Divider()
            HStack {
                Text("保存为本地 LRC，可恢复原版。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存并使用", action: save).buttonStyle(.borderedProminent).disabled(match == nil)
            }.padding(16)
        }
        .frame(width: 696, height: 480)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .onChange(of: selected) { _, _ in preview = .candidate }
        .onChange(of: settings.value) { _, _ in clearSearch() }
        .onDisappear { task?.cancel() }
        .alert("未能保存歌词", isPresented: Binding(
            get: { savingError != nil }, set: { if !$0 { savingError = nil } }
        )) { Button("好") {} } message: { Text(savingError ?? "") }
    }

    @State private var savingError: String?

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("搜索在线歌词").font(.headline)
                Text(context.request.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack {
                TextField("歌曲名", text: $title)
                TextField("艺术家（选填）", text: $artist).frame(maxWidth: 206)
                Button("搜索", action: search).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction).disabled(!canSearch)
            }
            HStack {
                Text(settings.value.enabled ? "来源 · " + settings.value.sourceName : "在线搜索已关闭")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("来源设置…") { showsSettings.toggle() }
                    .buttonStyle(.borderless)
                    .popover(isPresented: $showsSettings, arrowEdge: .bottom) {
                        Form { OnlineLyricsSourceSettings(settings: settings) }
                            .formStyle(.grouped).frame(width: 420)
                    }
            }.font(.caption)
        }.padding(16)
    }

    @ViewBuilder private var results: some View {
        if !matches.isEmpty {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("搜索结果").font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(matches.count) 个版本").font(.caption).foregroundStyle(.secondary)
                    }.padding(.horizontal, 10).padding(.top, 10)
                    List(matches, selection: $selected) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.title).fontWeight(.medium).lineLimit(1)
                            Text(metadata(entry)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text(entry.document.isTimed ? "同步歌词" : "纯文本")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        .tag(entry.id)
                    }.listStyle(.plain)
                }.frame(width: 268)
                Divider()
                if let match {
                    previewPane(match).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("选择一个歌词版本", systemImage: "text.alignleft")
                }
            }
        } else {
            Group {
                if requestID != nil { ProgressView("正在查找歌词…") }
                else if !settings.value.enabled {
                    ContentUnavailableView("在线搜索已关闭", systemImage: "globe",
                                           description: Text("在「来源设置」中开启后即可搜索。"))
                } else if settings.value.endpoint == nil {
                    ContentUnavailableView("请填写 API 地址", systemImage: "network",
                                           description: Text("在「来源设置」中保存自定义服务的地址。"))
                } else if let error {
                    ContentUnavailableView("搜索未完成", systemImage: "exclamationmark.circle", description: Text(error))
                } else if searched {
                    ContentUnavailableView("没有找到歌词", systemImage: "magnifyingglass",
                                           description: Text("可以调整歌曲名，或清空艺术家后再搜索。"))
                } else {
                    ContentUnavailableView("查找可用版本", systemImage: "magnifyingglass",
                                           description: Text("搜索后可以预览歌词和时间轴。"))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func previewPane(_ match: OnlineLyricMatch) -> some View {
        let document = preview == .candidate ? match.document : context.original
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("预览对象", selection: $preview) {
                    Text(Preview.candidate.rawValue).tag(Preview.candidate)
                    Text(Preview.current.rawValue).tag(Preview.current)
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 186)
                Spacer()
                Button(playback.snapshot.state == .playing && stillPlayingThisTrack ? "暂停" : "播放并对轴") {
                    if stillPlayingThisTrack { playback.togglePlayback() }
                }
                .disabled(!stillPlayingThisTrack || playback.isLoading || playback.isCommandRunning || document?.isTimed != true)
            }.padding(10)
            Divider()
            if let document {
                previewSummary(match, document: document)
                OnlineLyricLines(document: document, playback: playback, trackID: context.request.track.id)
                    .id(PreviewIdentity(match: match.id, preview: preview))
            } else {
                ContentUnavailableView("当前没有歌词", systemImage: "text.alignleft")
            }
        }
    }

    @ViewBuilder private func previewSummary(_ match: OnlineLyricMatch, document: LyricsDocument) -> some View {
        let kind = document.isTimed ? "同步歌词" : "无时间轴"
        VStack(alignment: .leading, spacing: 4) {
            if preview == .candidate {
                Text([match.duration.map(PlaybackControls.time), kind].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                if let delta = match.durationDifference(from: context.duration) {
                    Text("比当前歌曲\(delta > 0 ? "长" : "短") \(abs(delta)) 秒，时间轴可能对不上。")
                        .foregroundStyle(.orange)
                }
            } else {
                Text([context.source, kind].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
            }
            if !stillPlayingThisTrack { Text("已切换歌曲，仍在预览「\(context.request.title)」的歌词。").foregroundStyle(.secondary) }
        }.font(.caption).padding(.horizontal, 12).padding(.top, 7)
    }

    private struct PreviewIdentity: Hashable {
        let match: Int
        let preview: Preview
    }

    private func metadata(_ entry: OnlineLyricMatch) -> String {
        [entry.artist, entry.album, entry.duration.map(PlaybackControls.time)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func clearSearch() {
        task?.cancel()
        task = nil
        requestID = nil
        matches = []
        selected = nil
        searched = false
        error = nil
    }

    private func search() {
        guard canSearch else { return }
        clearSearch()
        let id = UUID()
        requestID = id
        let query = (title, artist)
        let preferences = settings.value
        task = Task {
            defer {
                if requestID == id {
                    requestID = nil
                    task = nil
                }
            }
            do {
                let found = try await service.search(title: query.0, artist: query.1, preferences: preferences)
                guard !Task.isCancelled, requestID == id else { return }
                matches = found
                selected = found.first?.id
                searched = true
            } catch {
                guard !Task.isCancelled, requestID == id else { return }
                self.error = error.localizedDescription
            }
        }
    }

    private func save() {
        guard !saving, let match else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.saveOnline(match, for: context.request.track.id)
                dismiss()
            } catch {
                savingError = "无法保存本地歌词，请检查可用空间后重试。"
            }
        }
    }
}

private struct OnlineLyricLines: View {
    let document: LyricsDocument
    let playback: PlaybackModel
    let trackID: String
    @State private var followPlayback = true
    private var current: Int? {
        guard playback.selectedTrack?.id == trackID else { return nil }
        return document.displayID(at: playback.snapshot.position, hideBlanks: true)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(document.displayLines(hideBlanks: true)) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            if let seconds = line.time {
                                Button(PlaybackControls.time(seconds)) {
                                    guard playback.selectedTrack?.id == trackID else { return }
                                    playback.seek(to: seconds)
                                }
                                .buttonStyle(.borderless).font(.caption.monospacedDigit())
                                .disabled(playback.selectedTrack?.id != trackID || !playback.canSeek || seconds >= playback.snapshot.duration)
                                .accessibilityLabel("跳转到 \(PlaybackControls.time(seconds))")
                                .frame(width: 41, alignment: .leading)
                            }
                            Text(verbatim: line.text)
                                .font(.callout)
                                .foregroundStyle(current == line.id ? Color.accentColor : .primary)
                                .accessibilityValue(current == line.id ? "当前歌词" : "")
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(current == line.id ? Color.accentColor.opacity(0.13) : .clear,
                                    in: RoundedRectangle(cornerRadius: 5))
                        .id(line.id)
                    }
                }.padding(8)
            }
            .onScrollPhaseChange { _, phase in if phase == .interacting { followPlayback = false } }
            .onChange(of: current, initial: true) {
                if followPlayback, let current { proxy.scrollTo(current, anchor: .center) }
            }
            if !followPlayback, let current {
                Button("回到当前行") { followPlayback = true; proxy.scrollTo(current, anchor: .center) }
                    .font(.caption).buttonStyle(.borderless).padding(8)
            }
        }
    }
}
