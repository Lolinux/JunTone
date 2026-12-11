import SwiftUI
import UniformTypeIdentifiers

struct LyricEditorContext: Identifiable {
    let id = UUID()
    let trackID: String
    let title: String
    let source: String?
    let document: LyricsDocument?
}

struct LyricEditor: View {
    let context: LyricEditorContext
    let model: LyricsModel
    let playback: PlaybackModel
    @State private var draft: LyricDraft
    @FocusState private var focus: Int?
    @State private var selection: Int?
    @State private var confirmDiscard = false
    @State private var saving = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(context: LyricEditorContext, model: LyricsModel, playback: PlaybackModel) {
        self.context = context
        self.model = model
        self.playback = playback
        let draft = LyricDraft(document: context.document)
        _draft = State(initialValue: draft)
        _selection = State(initialValue: draft.rows.first?.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(draft.rows.enumerated(), id: \.element.id) { index, row in
                            line(row, number: index + 1).id(row.id)
                        }
                    }.padding(10)
                }
                .background(.background)
                .overlay {
                    if draft.rows.isEmpty { Text("插入一行，开始编辑").foregroundStyle(.secondary) }
                }
                Divider()
                VStack(spacing: 12) {
                    LyricTransport(playback: playback, trackID: context.trackID, selection: selection) { id, time in
                        guard selection == id else { return }
                        focus = nil
                        selection = draft.mark(id, at: time)
                        if let selection { proxy.scrollTo(selection, anchor: .center) }
                    }
                    controls(proxy)
                    if let issue = draft.export().timingIssue {
                        Button {
                            focus = nil
                            selection = issue.id
                            proxy.scrollTo(issue.id, anchor: .center)
                        } label: {
                            Label(issue.error.localizedDescription, systemImage: "exclamationmark.triangle")
                        }.buttonStyle(.borderless).font(.caption).help("定位到这一行")
                    }
                }.padding(.horizontal, 18).padding(.vertical, 12)
            }
            Divider()
            footer
        }
        .frame(width: 692, height: 500)
        .disabled(saving)
        .interactiveDismissDisabled(draft.isDirty || saving)
        .onChange(of: focus) {
            draft.endTyping()
            if let focus { selection = focus }
        }
        .alert("放弃未保存的修改？", isPresented: $confirmDiscard) {
            Button("继续编辑", role: .cancel) {}
            Button("放弃修改", role: .destructive) { dismiss() }
        }
        .alert("未能完成操作", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("好") {} } message: { Text(error ?? "") }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(context.document == nil ? "新建歌词" : "编辑歌词").font(.headline)
                Text([context.title, context.source].compactMap { $0 }.joined(separator: " · "))
                    .lineLimit(1).foregroundStyle(.secondary)
            }
            Spacer()
            Button("粘贴歌词", systemImage: "doc.on.clipboard", action: paste)
                .help("按行粘贴到选中行下方 (⇧⌘V)").keyboardShortcut("v", modifiers: [.command, .shift])
            Group {
                Button("撤销", systemImage: "arrow.uturn.backward") { history(undo: true) }
                    .keyboardShortcut("z").disabled(!draft.canUndo).help("撤销 (⌘Z)")
                Button("重做", systemImage: "arrow.uturn.forward") { history(undo: false) }
                    .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!draft.canRedo).help("重做 (⇧⌘Z)")
            }.labelStyle(.iconOnly)
        }.padding(18)
    }

    private func line(_ row: EditableLyric, number: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            let seconds = row.milliseconds.map { Double(max(0, $0 + draft.offset)) / 1000 }
            Button("试听第 \(number) 行", systemImage: "play.fill") {
                guard let seconds else { return }
                focus = nil
                selection = row.id
                playback.previewLyric(at: seconds, for: context.trackID)
            }
            .labelStyle(.iconOnly).font(.caption).buttonStyle(.borderless).help("从这一行开始试听")
            .disabled(seconds == nil || playback.selectedTrack?.id != context.trackID || !playback.canSeek ||
                      (seconds ?? 0) >= playback.snapshot.duration)
            LyricTimestamp(row: row, number: number, draft: draft) {
                focus = row.id
                selection = row.id
            }
            TextField(row.milliseconds == nil ? "输入歌词或粘贴多行文本" : "空行", text: Binding(
                get: { row.text }, set: { edit(row, text: $0) }), axis: .vertical)
                .textFieldStyle(.plain).focused($focus, equals: row.id)
                .accessibilityLabel("第 \(number) 行歌词")
        }
        .padding(.vertical, 8).padding(.horizontal, 10)
        .background(selection == row.id ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
    }

    private func controls(_ proxy: ScrollViewProxy) -> some View {
        HStack {
            Button("插入行", systemImage: "plus") {
                guard let id = draft.insert(after: selection) else { return }
                selection = id
                Task { @MainActor in
                    await Task.yield()
                    proxy.scrollTo(id, anchor: .center)
                    focus = id
                }
            }.disabled(draft.rows.count >= 20_000).help("在选中行下方插入一行")
            Button("删除行", systemImage: "minus") {
                guard let selection, let index = draft.rows.firstIndex(where: { $0.id == selection }) else { return }
                focus = nil
                draft.remove(selection)
                self.selection = draft.rows.indices.contains(index) ? draft.rows[index].id : draft.rows.last?.id
            }.disabled(selection == nil)
            Spacer()
            let timed = draft.rows.first { $0.id == selection }?.milliseconds != nil
            HStack(spacing: 6) {
                Text("当前行").fixedSize().foregroundStyle(.secondary)
                Button("−0.1 秒") { if let selection { draft.nudge(selection, by: -100) } }
                    .help("仅当前行提前 0.1 秒")
                Button("+0.1 秒") { if let selection { draft.nudge(selection, by: 100) } }
                    .help("仅当前行延后 0.1 秒")
            }.disabled(!timed)
            Divider().frame(height: 16).padding(.horizontal, 4)
            HStack(spacing: 6) {
                Text("整体校准").fixedSize().foregroundStyle(.secondary)
                Button("整体提前 0.1 秒", systemImage: "minus") { draft.shift(by: -100) }
                    .labelStyle(.iconOnly).help("全部提前 0.1 秒").disabled(draft.offset <= -30_000)
                Text(String(format: "%+.1f 秒", Double(draft.offset) / 1000)).monospacedDigit().frame(width: 56)
                Button("整体延后 0.1 秒", systemImage: "plus") { draft.shift(by: 100) }
                    .labelStyle(.iconOnly).help("全部延后 0.1 秒").disabled(draft.offset >= 30_000)
                Button("重置校准", systemImage: "arrow.counterclockwise") { draft.shift(by: -draft.offset) }
                    .labelStyle(.iconOnly).help("重置校准").disabled(draft.offset == 0)
            }.disabled(!draft.isTimed)
        }.controlSize(.small).fixedSize(horizontal: false, vertical: true)
    }

    private func paste() {
        do {
            let text = NSPasteboard.general.string(forType: .string) ?? ""
            let first = try draft.paste(text, after: selection)
            focus = nil
            selection = first
        } catch { self.error = error.localizedDescription }
    }

    private func edit(_ row: EditableLyric, text: String) {
        if !row.text.contains("\n"), text.contains(where: \.isNewline),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do { try draft.paste(text, after: row.id, replacing: true) }
            catch { self.error = error.localizedDescription }
        } else { draft.replace(row.id, with: text) }
    }

    private var footer: some View {
        HStack {
            Text(draft.isTimed ? "点击时间可修改，点击 ▶ 从该行试听。" : "可直接保存纯文本，或按 ⌘↩ 逐行打轴。").font(.caption).foregroundStyle(.secondary)
            Spacer()
            if saving { ProgressView().controlSize(.small) }
            Button("取消") {
                if draft.isDirty { confirmDiscard = true } else { dismiss() }
            }.keyboardShortcut(.cancelAction)
            Button("另存为 LRC…", action: save).keyboardShortcut("s")
                .buttonStyle(.borderedProminent).disabled(draft.rows.isEmpty || draft.export().timingIssue != nil)
        }.padding(18)
    }

    private func history(undo: Bool) {
        focus = nil
        if undo { draft.undo() } else { draft.redo() }
        if !draft.rows.contains(where: { $0.id == selection }) { selection = draft.rows.first?.id }
    }

    private func save() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSSavePanel()
        panel.title = "另存为 LRC"
        panel.allowedContentTypes = [UTType(filenameExtension: "lrc") ?? .plainText]
        panel.nameFieldStringValue = context.title.replacingOccurrences(of: "/", with: "-") + " - 编辑版.lrc"
        panel.message = "请选择新的文件名，已有文件不会被覆盖。"
        draft.endTyping()
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            saving = true
            let export = draft.export()
            Task {
                defer { saving = false }
                do {
                    try await model.saveEdit(export, for: context.trackID, to: url)
                    dismiss()
                } catch {
                    self.error = (error as? LocalizedError)?.errorDescription ?? "请检查保存位置和访问权限后重试。"
                }
            }
        }
    }
}
