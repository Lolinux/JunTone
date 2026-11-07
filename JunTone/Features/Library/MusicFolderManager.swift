import SwiftUI
import UniformTypeIdentifiers

struct MusicFolderManager: View {
    let workspace: MusicWorkspace
    private var model: MusicLibraryModel { workspace.library }
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var isChoosing = false
    @State private var authorizing: MusicFolder?
    @State private var confirmation: Confirmation?

    private enum Confirmation {
        case remove(MusicFolder), relocate(MusicFolder, URL)
        var title: String {
            switch self {
            case .remove(let folder): "移除“\(folder.name)”？"
            case .relocate(let folder, _): "重新关联“\(folder.name)”？"
            }
        }
        var message: String {
            switch self {
            case .remove: "只移除这个文件夹的曲库记录，不会删除音乐文件。"
            case .relocate: "所选位置与原位置不同。关联后会重新读取该位置的歌曲，原文件不会被移动或删除。"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("音乐来源").font(.title2.weight(.semibold))
                    Text("管理音乐来源，歌曲会汇入同一个音乐库。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismissWindow(id: "music-folders") }.keyboardShortcut(.cancelAction)
            }.padding(20)
            Divider()
            if model.folders.isEmpty {
                ContentUnavailableView("还没有音乐文件夹", systemImage: "folder.badge.plus", description: Text("添加本机或外置磁盘中的文件夹，可以一次多选。"))
                    .frame(maxHeight: .infinity)
            } else {
                List(model.folders) { folder in folderRow(folder) }
                    .listStyle(.inset).scrollContentBackground(.hidden)
            }
            if let error = model.errorMessage {
                Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 12)
            }
            if model.isWorking || model.activity != nil { LibraryImportStatusView(model: model) }
            Divider()
            HStack {
                Button("添加文件夹…", systemImage: "plus") { choose(nil) }
                Spacer()
                Button("检查状态", systemImage: "arrow.clockwise") { model.checkAvailability() }
                    .help("检查磁盘连接和访问权限，不重新读取歌曲信息")
            }.disabled(model.isWorking).padding(16)
        }
        .frame(width: 640, height: 500)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder], allowsMultipleSelection: authorizing == nil) { result in
            switch result {
            case .success(let urls):
                if let folder = authorizing, let url = urls.first {
                    if !folder.location.isEmpty && url.standardizedFileURL.path != folder.location { confirmation = .relocate(folder, url) }
                    else { model.reauthorize(folder.id, url: url) }
                } else { model.add(urls) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { model.pickerFailed() }
            }
        }
        .confirmationDialog(confirmation?.title ?? "", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), titleVisibility: .visible) {
            if let confirmation {
                switch confirmation {
                case .remove(let folder): Button("移除文件夹", role: .destructive) { model.remove(folder.id) }
                case .relocate(let folder, let url): Button("重新关联") { model.reauthorize(folder.id, url: url) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { Text(confirmation?.message ?? "") }
        .onAppear {
            if workspace.pendingFolderAdd { workspace.pendingFolderAdd = false; choose(nil) }
            else { model.checkAvailability() }
        }
        .onChange(of: workspace.pendingFolderAdd) {
            if workspace.pendingFolderAdd { workspace.pendingFolderAdd = false; choose(nil) }
        }
    }

    private func choose(_ folder: MusicFolder?) { authorizing = folder; isChoosing = true }

    private func folderRow(_ folder: MusicFolder) -> some View {
        HStack(spacing: 12) {
            Image(systemName: folder.state == .offline ? "externaldrive.badge.xmark" : "folder.fill")
                .font(.system(size: 24)).foregroundStyle(.secondary).frame(width: 36)
            VStack(alignment: .leading, spacing: 5) {
                Text(folder.name).font(.body.weight(.medium)).lineLimit(1)
                Text(folder.location.isEmpty ? "位置待确认" : folder.location)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(folder.location)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 5) {
                Text("\(folder.trackCount) 首").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 5) {
                    Circle().fill(folder.state == .available ? Color.green : Color.orange).frame(width: 5, height: 5)
                    Text(folder.state.title).font(.caption).foregroundStyle(.secondary)
                }
            }
            if folder.state == .needsAuthorization {
                Button("重新授权…") { choose(folder) }.controlSize(.small).disabled(model.isWorking)
            }
            Menu {
                Button("更新此文件夹", systemImage: "arrow.clockwise") { model.rescan(folder.id) }
                Button("重新授权…", systemImage: "folder.badge.questionmark") { choose(folder) }
                Divider()
                Button("移除…", systemImage: "minus.circle", role: .destructive) { confirmation = .remove(folder) }
            } label: {
                Label("文件夹操作", systemImage: "ellipsis").labelStyle(.iconOnly).frame(width: 24, height: 28)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("\(folder.name)的操作")
            .disabled(model.isWorking)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }
}
