struct LibraryImportActivity: Equatable, Sendable {
    enum Operation: Equatable, Sendable { case restore, select, rescan }
    enum State: Equatable, Sendable {
        case running, cancelling, completed, cancelled, failed
    }

    let operation: Operation
    var progress: LibraryScanProgress
    var state: State = .running
    var scanReport: LibraryScanReport? = nil
    var sourceName: String? = nil
    var resultTitle: String? = nil
    var notice: String? = nil

    var title: String {
        if state == .running, let sourceName { return "正在处理“\(sourceName)”" }
        if state == .completed, let resultTitle { return resultTitle }
        return switch state {
        case .cancelling: "正在取消…"
        case .completed: scanReport?.isUnchanged == true ? "音乐库已是最新" : "曲库已更新"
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
}
