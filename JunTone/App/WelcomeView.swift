import SwiftUI
import UniformTypeIdentifiers

struct WelcomeView: View {
    @State private var library = LibraryFolderModel()
    @State private var isChoosingFolder = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "music.note")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            Text("钧天")
                .font(.largeTitle.weight(.medium))

            Text("Your Music. Your Way.")
                .font(.title3)
                .foregroundStyle(.secondary)

            Text("你的音乐，由你定义。")
                .foregroundStyle(.secondary)

            Divider().frame(width: 320).padding(.vertical, 10)

            if let summary = library.summary {
                Label(summary.name, systemImage: "folder")
                    .font(.headline)
                    .lineLimit(2)
                Text("\(summary.scan.flacCount) 个 FLAC 文件")
                    .font(.title2.monospacedDigit())
                if summary.scan.skippedItemCount > 0 {
                    Text("有 \(summary.scan.skippedItemCount) 个项目无法读取，已跳过。")
                        .foregroundStyle(.secondary)
                }
            } else if !library.isWorking {
                Text("添加音乐文件夹，开始整理你的本地音乐。")
                    .foregroundStyle(.secondary)
            }

            if library.isWorking {
                ProgressView("正在读取音乐目录…")
                Button("取消扫描") { library.cancel() }
            }

            if let error = library.errorMessage {
                Text(error)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .accessibilityLabel("错误：\(error)")
            }
            if let status = library.statusMessage {
                Text(status).foregroundStyle(.secondary)
            }

            HStack {
                Button(library.summary == nil ? "添加音乐文件夹" : "更换音乐文件夹", systemImage: "folder.badge.plus") {
                    isChoosingFolder = true
                }
                .buttonStyle(.borderedProminent)
                if library.summary != nil || library.errorMessage != nil {
                    Button("重新扫描", systemImage: "arrow.clockwise") { library.restore() }
                }
            }
            .disabled(library.isWorking)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minWidth: 640, minHeight: 420)
        .padding(32)
        .task { library.restoreIfNeeded() }
        .fileImporter(
            isPresented: $isChoosingFolder,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { library.select(url) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { library.pickerFailed() }
            }
        }
    }
}

#Preview {
    WelcomeView()
}
