import Foundation

struct LibraryImportActivity: Equatable, Sendable {
    enum Operation: Equatable, Sendable { case restore, select, rescan }
    enum State: Equatable, Sendable {
        case running, cancelling, completed(Int), cancelled, failed
    }

    let operation: Operation
    let startedAt: Date
    var finishedAt: Date?
    var progress: LibraryScanProgress
    var state: State = .running

    var title: String {
        switch state {
        case .cancelling: "正在取消…"
        case .completed(let count): "曲库已更新，共 \(count) 首"
        case .cancelled: "已取消导入"
        case .failed: "曲库更新未完成"
        case .running:
            switch operation {
            case .restore: "正在恢复曲库"
            case .select: "正在导入音乐"
            case .rescan: "正在更新曲库"
            }
        }
    }

    var fraction: Double? {
        guard state == .running || state == .cancelling,
              case .metadata(let completed, let total) = progress, total > 0 else { return nil }
        return Double(min(max(0, completed), total)) / Double(total)
    }

    func elapsedDescription(at date: Date) -> String {
        let seconds = max(0, (finishedAt ?? date).timeIntervalSince(startedAt))
        guard seconds >= 1 else { return "用时不足 1 秒" }
        let total = Int(min(seconds, 359_999))
        return total < 60 ? "已用时 \(total) 秒" : String(format: "已用时 %d:%02d", total / 60, total % 60)
    }
}
