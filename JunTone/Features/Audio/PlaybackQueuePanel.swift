import SwiftUI

struct PlaybackQueuePanel: View {
    let model: PlaybackModel
    let library: MusicLibrarySnapshot
    var compact = false
    let close: () -> Void

    var body: some View {
        let tracks = model.queue.tracks
        let maximumHeight = min(480, max(260, 88 + CGFloat(tracks.count) * 50 + (model.mode == .shuffle ? 36 : 0)))
        VStack(spacing: 0) {
            HStack {
                Text("播放队列").font(.headline)
                Text("\(tracks.count) 首").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("关闭队列", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("关闭队列")
            }.padding(16)
            if !tracks.isEmpty && !compact {
                HStack {
                    Text("拖入添加 · 拖动排序").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }.padding(.horizontal, 16).padding(.bottom, 10)
                if model.mode == .shuffle {
                    HStack {
                        Text("当前为随机播放").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("按顺序播放") { model.mode = .sequential }.controlSize(.small)
                    }.padding(.horizontal, 16).padding(.bottom, 10)
                }
            }
            Divider()
            QueueTable(model: model, library: library)
                .overlay {
                    if tracks.isEmpty {
                        if compact {
                            Text("队列为空").foregroundStyle(.secondary).allowsHitTesting(false)
                        } else {
                            ContentUnavailableView("队列为空", systemImage: "list.bullet.rectangle", description: Text("从音乐库拖入歌曲，或右键选择“加入队列”。"))
                                .allowsHitTesting(false)
                        }
                    }
                }
        }
        .frame(maxWidth: .infinity).frame(maxHeight: maximumHeight, alignment: .top)
    }

}
