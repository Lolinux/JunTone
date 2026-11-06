import SwiftUI

/// Observes frequent progress/timer changes here, keeping the library list stable.
struct LibraryImportStatusView: View {
    let model: LibraryFolderModel

    var body: some View {
        if let activity = model.activity {
            if model.isWorking {
                TimelineView(.periodic(from: activity.startedAt, by: 1)) { context in
                    card(activity, now: context.date)
                }
            } else {
                card(activity, now: activity.finishedAt ?? Date())
            }
        }
    }

    private func card(_ activity: LibraryImportActivity, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(activity.title).font(.headline)
                Spacer()
                Text(activity.elapsedDescription(at: now))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                if model.isWorking {
                    Button(model.isCancelling ? "正在取消…" : "取消导入") { model.cancel() }
                        .disabled(!model.canCancel)
                } else {
                    Button("关闭提示", systemImage: "xmark") { model.dismissActivity() }
                        .labelStyle(.iconOnly).help("关闭导入提示")
                }
            }
            if activity.state == .running {
                Text(activity.progress.caption).font(.subheadline).monospacedDigit()
                if let fraction = activity.fraction {
                    HStack {
                        ProgressView(value: fraction).progressViewStyle(.linear)
                            .accessibilityLabel("歌曲信息处理进度")
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit().frame(minWidth: 44, alignment: .trailing)
                    }
                } else {
                    ProgressView().progressViewStyle(.linear)
                        .accessibilityLabel(activity.progress.caption)
                }
                Text(model.summary == nil ? "正在后台建立曲库，完成后将显示歌曲。" : "正在后台处理，已有曲库仍可搜索和播放。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if activity.state == .cancelling {
                ProgressView().progressViewStyle(.linear)
                Text("正在停止后台读取，请稍候。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if activity.state == .cancelled, model.summary != nil {
                Text("已有曲库仍可使用。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 20).padding(.bottom, 12)
    }
}
