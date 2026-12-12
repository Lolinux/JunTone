import AppKit

@MainActor
final class AppLifecycle: NSObject, NSApplicationDelegate {
    weak var workspace: MusicWorkspace?
    private var waiting = false
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let workspace else { return true }
        workspace.listening.reopen()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let workspace else { return .terminateNow }
        guard !waiting else { return .terminateLater }
        waiting = true
        workspace.listening.close()
        workspace.systemPlayback.close()
        Task {
            await workspace.playbackSession.flush()
            await workspace.history.flush()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
