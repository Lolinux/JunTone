import SwiftUI

/// Observes progress here, keeping the library list stable.
@MainActor
protocol LibraryImportPresenting {
    var activity: LibraryImportActivity? { get }
    var summary: LibraryFolderSummary? { get }
    var isWorking: Bool { get }
    var isCancelling: Bool { get }
    var canCancel: Bool { get }
    func cancel()
    func dismissActivity()
}

extension LibraryFolderModel: LibraryImportPresenting {}

struct LibraryImportStatusView: View {
    let model: any LibraryImportPresenting

    var body: some View {
        if let activity = model.activity {
            card(activity)
        }
    }

    private func card(_ activity: LibraryImportActivity) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(activity.title).font(.headline).lineLimit(1)
                Spacer()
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
            } else if activity.state == .completed {
                if let report = activity.scanReport, !report.isUnchanged { Text(report.caption).font(.caption).foregroundStyle(.secondary) }
                if let notice = activity.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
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
