import SwiftUI
import UniformTypeIdentifiers

struct LyricEditorContext: Identifiable {
    let id = UUID()
    let trackID: String
    let title: String
    let source: String?
    let document: LyricsDocument
}

struct LyricEditor: View {
    let context: LyricEditorContext
    let model: LyricsModel
    @State private var draft: LyricDraft
    @FocusState private var focus: Int?
    @State private var selection: Int?
    @State private var confirmDiscard = false
    @State private var saving = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(context: LyricEditorContext, model: LyricsModel) {
        self.context = context
        self.model = model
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
                controls(proxy)
            }
            Divider()
            footer
        }
        .frame(width: 610, height: 470)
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
        .alert("未能完成另存", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("好") {} } message: { Text(error ?? "") }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("编辑歌词").font(.headline)
                Text([context.title, context.source].compactMap { $0 }.joined(separator: " · "))
                    .lineLimit(1).foregroundStyle(.secondary)
            }
            Spacer()
            Group {
                Button("撤销", systemImage: "arrow.uturn.backward") { history(undo: true) }
                    .keyboardShortcut("z").disabled(!draft.canUndo).help("撤销 (⌘Z)")
                Button("重做", systemImage: "arrow.uturn.forward") { history(undo: false) }
                    .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!draft.canRedo).help("重做 (⇧⌘Z)")
            }.labelStyle(.iconOnly)
        }.padding(18)
    }

    private func line(_ row: EditableLyric, number: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(draft.isTimed ? draft.timeLabel(for: row) : String(number))
                .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                .frame(width: draft.isTimed ? 78 : 38, alignment: .trailing)
                .onTapGesture { focus = row.id }
            TextField("空行", text: Binding(get: { row.text }, set: { draft.replace(row.id, with: $0) }), axis: .vertical)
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
            if draft.isTimed {
                Text("整体校准").foregroundStyle(.secondary)
                Button("提前 0.1 秒", systemImage: "minus") { draft.shift(by: -100) }
                    .labelStyle(.iconOnly).help("提前 0.1 秒").disabled(draft.offset <= -30_000)
                Text(String(format: "%+.1f 秒", Double(draft.offset) / 1000))
                    .monospacedDigit().frame(width: 62)
                Button("延后 0.1 秒", systemImage: "plus") { draft.shift(by: 100) }
                    .labelStyle(.iconOnly).help("延后 0.1 秒").disabled(draft.offset >= 30_000)
                Button("重置校准", systemImage: "arrow.counterclockwise") { draft.shift(by: -draft.offset) }
                    .labelStyle(.iconOnly).help("重置校准").disabled(draft.offset == 0)
            } else { Text("纯文本 · 无时间轴").foregroundStyle(.secondary) }
        }.controlSize(.small).padding(.horizontal, 18).padding(.vertical, 12)
    }

    private var footer: some View {
        HStack {
            Text("另存后自动关联，原文件保留。").font(.caption).foregroundStyle(.secondary)
            Spacer()
            if saving { ProgressView().controlSize(.small) }
            Button("取消") {
                if draft.isDirty { confirmDiscard = true } else { dismiss() }
            }.keyboardShortcut(.cancelAction)
            Button("另存为 LRC…", action: save).keyboardShortcut("s")
                .buttonStyle(.borderedProminent).disabled(draft.rows.isEmpty)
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
