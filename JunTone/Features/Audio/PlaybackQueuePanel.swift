import SwiftUI

struct PlaybackQueuePanel: View {
    let model: PlaybackModel
    let library: MusicLibrarySnapshot
    let close: () -> Void

    var body: some View {
        let tracks = model.queue.tracks
        VStack(spacing: 0) {
            HStack {
                Text("播放队列").font(.headline)
                Text("\(tracks.count) 首").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("关闭队列", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("关闭队列")
            }.padding(16)
            if tracks.isEmpty {
                ContentUnavailableView("队列为空", systemImage: "list.bullet.rectangle", description: Text("双击音乐库中的歌曲开始播放。"))
            } else {
                HStack {
                    Text("拖动歌曲调整顺序").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }.padding(.horizontal, 16).padding(.bottom, 10)
                if model.mode == .shuffle {
                    HStack {
                        Text("当前为随机播放").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("按顺序播放") { model.mode = .sequential }.controlSize(.small)
                    }.padding(.horizontal, 16).padding(.bottom, 10)
                }
                Divider()
                QueueTable(model: model, library: library)

            }
        }
        .frame(width: 320).frame(maxHeight: .infinity, alignment: .top)
        .background(.background.secondary)
    }

}
