import SwiftUI
import UniformTypeIdentifiers

struct LayoutChooser: ViewModifier {
    let model: WorkspaceLayoutModel
    let appearance: AppearanceModel
    @Environment(\.openSettings) private var openSettings
    @State private var presented = false
    @State private var draft: LayoutTemplate?
    @State private var importing = false
    @State private var pendingDeletion: LayoutTemplate?
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("布局", systemImage: "rectangle.3.group") { presented.toggle() }
                        .help("布局与模板")
                        .popover(isPresented: $presented, arrowEdge: .bottom) { chooser }
                }
            }
            .sheet(item: $draft) { item in
                LayoutNameSheet(model: model, item: item, importing: importing)
            }
            .alert("删除布局模板？", isPresented: Binding(
                get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
            ), presenting: pendingDeletion) { item in
                Button("删除", role: .destructive) {
                    do { try model.deleteTemplate(item) }
                    catch { failure = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            } message: { item in
                Text("删除“\(item.name)”后，当前布局保持不变。")
            }
            .alert("布局操作未完成", isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) { Button("好") {} } message: { Text(failure ?? "") }
    }

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("布局").font(.headline)
                Spacer()
                Toggle("侧边栏", isOn: Binding(get: { model.value.sidebarVisible }, set: model.setSidebarVisible))
                    .toggleStyle(.switch).controlSize(.small)
            }
            HStack(spacing: 12) {
                ForEach(LayoutPreset.allCases, id: \.self) { preset in
                    Button { choose(preset.layout) } label: {
                        LayoutPreview(preset: preset, selected: model.selectedName == preset.rawValue)
                    }.buttonStyle(.plain).accessibilityLabel(preset.rawValue)
                        .accessibilityAddTraits(model.selectedName == preset.rawValue ? .isSelected : [])
                }
            }
            Picker("悬浮面板", selection: Binding(get: { model.value.panel }, set: model.setPanel)) {
                Text("收起").tag(FloatingMusicPanel?.none)
                Text("歌词").tag(FloatingMusicPanel.lyrics)
                Text("队列").tag(FloatingMusicPanel.queue)
            }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("悬浮面板")
            Button("外观设置…", systemImage: "paintpalette") {
                presented = false
                appearance.page = .interface
                openSettings()
            }.buttonStyle(.borderless)
            Divider()
            if model.templatesUnavailable {
                Text(LayoutTemplateError.collection.localizedDescription).font(.callout).foregroundStyle(.secondary)
            } else {
                if !model.templates.isEmpty {
                    Text("我的模板").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(model.templates) { item in
                                HStack {
                                    Button { presented = false; model.apply(item) } label: {
                                        HStack {
                                            Text(verbatim: item.name).lineLimit(1)
                                            Spacer()
                                            if model.selectedName == item.name { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain).help(item.name)
                                    Menu {
                                        Button("导出模板…", systemImage: "square.and.arrow.up") { exportTemplate(item) }
                                        Divider()
                                        Button("删除模板…", systemImage: "trash", role: .destructive) {
                                            presented = false
                                            pendingDeletion = item
                                        }
                                    } label: { Label("管理“\(item.name)”", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
                                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                }.frame(height: 30)
                            }
                        }
                    }.frame(height: CGFloat(min(5, model.templates.count)) * 30)
                }
                HStack {
                    Button("存为模板…", systemImage: "plus") {
                        presented = false
                        importing = false
                        draft = LayoutTemplate(name: model.suggestedName(for: "我的布局"), layout: model.value)
                    }
                    Spacer()
                    Button("导入…", systemImage: "square.and.arrow.down") { importTemplate() }
                    Button("导出…", systemImage: "square.and.arrow.up") {
                        let name = model.selectedName ?? "我的布局"
                        exportTemplate(LayoutTemplate(name: name, layout: model.value))
                    }.help("导出当前布局")
                }.buttonStyle(.borderless)
            }
        }.padding(18).frame(width: 338)
    }

    private func choose(_ layout: WorkspaceLayout) {
        presented = false
        model.apply(layout)
    }

    private func importTemplate() {
        presented = false
        let panel = NSOpenPanel()
        panel.title = "导入布局模板"
        panel.prompt = "导入"
        panel.allowedContentTypes = [.json]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    let item = try await Task.detached { try LayoutTemplate.read(from: url) }.value
                    importing = true
                    draft = LayoutTemplate(name: model.suggestedName(for: item.name), layout: item.layout)
                } catch { failure = error.localizedDescription }
            }
        }
    }

    private func exportTemplate(_ item: LayoutTemplate) {
        presented = false
        let panel = NSSavePanel()
        panel.title = "导出布局模板"
        panel.prompt = "导出"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = item.name.replacingOccurrences(of: "/", with: "-") + ".json"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do { try await Task.detached { try item.write(to: url) }.value }
                catch { failure = error.localizedDescription }
            }
        }
    }
}

private struct LayoutPreview: View {
    let preset: LayoutPreset
    let selected: Bool

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 3) {
                if preset.layout.sidebarVisible {
                    RoundedRectangle(cornerRadius: 3).fill(.secondary.opacity(0.35)).frame(width: 16)
                }
                RoundedRectangle(cornerRadius: 3).fill(.secondary.opacity(0.12))
                if let panel = preset.layout.panel {
                    RoundedRectangle(cornerRadius: 3).fill(Color.accentColor.opacity(0.18))
                        .frame(width: panel == .lyrics ? 42 : 26)
                        .overlay { Image(systemName: panel == .lyrics ? "quote.bubble" : "list.bullet").foregroundStyle(Color.accentColor) }
                }
            }.padding(5).frame(height: 54)
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: selected ? 2 : 1) }
            Text(preset.rawValue).font(.callout).foregroundStyle(selected ? Color.accentColor : Color.primary)
        }.frame(maxWidth: .infinity).contentShape(Rectangle())
    }
}

private struct LayoutNameSheet: View {
    let model: WorkspaceLayoutModel
    let item: LayoutTemplate
    let importing: Bool
    @State private var name = ""
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(importing ? "导入布局模板" : "存为布局模板").font(.headline)
            TextField("模板名称", text: $name).textFieldStyle(.roundedBorder)
                .onChange(of: name) { errorMessage = nil }
            if let errorMessage { Text(errorMessage).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(importing ? "保存并应用" : "保存") {
                    do {
                        try model.saveTemplate(named: name, layout: item.layout)
                        dismiss()
                    } catch { errorMessage = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width: 350).onAppear { name = item.name }
    }
}
