import AppKit
import Combine
import SwiftUI

/// Keep NavigationSplitView's native divider and toolbar. This adapter only
/// restores its width and records real divider drags, never rebuilding rows.
struct NativeSidebarLayoutObserver: NSViewRepresentable {
    let layout: WorkspaceLayoutModel

    func makeNSView(context: Context) -> Observer { Observer(layout: layout) }
    func updateNSView(_ view: Observer, context: Context) { view.restoreIfNeeded() }

    final class Observer: NSView {
        let model: WorkspaceLayoutModel
        private weak var split: NSSplitView?
        private var resizeObserver: AnyCancellable?
        private var requestedWidth: Double?
        private var restoring = false

        init(layout: WorkspaceLayoutModel) { model = layout; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { resizeObserver = nil; split = nil; requestedWidth = nil; return }
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func attach() {
            guard window != nil else { return }
            var parent = superview
            while let view = parent {
                if let found = view as? NSSplitView, found.isVertical {
                    split = found
                    resizeObserver = NotificationCenter.default.publisher(for: NSSplitView.didResizeSubviewsNotification, object: found)
                        .sink { [weak self] _ in MainActor.assumeIsolated { self?.splitResized() } }
                    restoreIfNeeded()
                    return
                }
                parent = view.superview
            }
        }

        func restoreIfNeeded() {
            if !model.value.sidebarVisible { requestedWidth = nil; return }
            guard let split, model.value.sidebarVisible,
                  let index = split.arrangedSubviews.firstIndex(where: { self.isDescendant(of: $0) }),
                  index < split.arrangedSubviews.count - 1, !split.isSubviewCollapsed(split.arrangedSubviews[index]),
                  requestedWidth != model.value.sidebarWidth else { return }
            requestedWidth = model.value.sidebarWidth
            let position = CGFloat(model.value.sidebarWidth)
            guard abs(split.arrangedSubviews[index].frame.width - position) > 1 else { return }
            // Applying after the SwiftUI update avoids changing geometry in its
            // reconciliation pass. Ignore queued work superseded by a drag.
            DispatchQueue.main.async { [weak self, weak split] in
                guard let self, let split, self.window != nil, self.isDescendant(of: split),
                      self.model.value.sidebarVisible, self.requestedWidth == self.model.value.sidebarWidth,
                      let index = split.arrangedSubviews.firstIndex(where: { self.isDescendant(of: $0) }),
                      index < split.arrangedSubviews.count - 1,
                      !split.isSubviewCollapsed(split.arrangedSubviews[index]) else { return }
                self.restoring = true
                split.setPosition(CGFloat(self.model.value.sidebarWidth), ofDividerAt: index)
                split.layoutSubtreeIfNeeded()
                self.restoring = false
            }
        }

        private func splitResized() {
            guard !restoring, let split,
                  let column = split.arrangedSubviews.first(where: { self.isDescendant(of: $0) }) else { return }
            // SwiftUI can deliver a template while AppKit still has the sidebar collapsed.
            // Retry once it actually opens, without persisting intermediate animation widths.
            guard model.value.sidebarVisible, !split.isSubviewCollapsed(column) else {
                requestedWidth = nil
                return
            }
            recordDrag()
            if requestedWidth != model.value.sidebarWidth { restoreIfNeeded() }
        }

        private func recordDrag() {
            guard !restoring, let split, model.value.sidebarVisible,
                  let column = split.arrangedSubviews.first(where: { self.isDescendant(of: $0) }),
                  !split.isSubviewCollapsed(column),
                  let event = NSApp.currentEvent, event.type == .leftMouseDragged,
                  event.window == split.window else { return }
            let point = split.convert(event.locationInWindow, from: nil)
            guard abs(point.x - column.frame.maxX) <= 12 else { return }
            let width = Double(column.frame.width)
            guard width >= WorkspaceLayout.sidebarRange.lowerBound, width <= WorkspaceLayout.sidebarRange.upperBound else { return }
            requestedWidth = width.rounded()
            model.setSidebarWidth(width)
        }
    }
}

/// AppKit handles window position/size and screen changes independently of
/// music data. Keep any existing SwiftUI autosave name rather than replacing it.
struct MainWindowFrameObserver: NSViewRepresentable {
    let attached: (NSWindow) -> Void
    func makeNSView(context: Context) -> Observer { Observer(attached: attached) }
    func updateNSView(_ view: Observer, context: Context) {}
    final class Observer: NSView {
        private let attached: (NSWindow) -> Void
        init(attached: @escaping (NSWindow) -> Void) {
            self.attached = attached
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            attached(window)
            guard window.frameAutosaveName.isEmpty else { return }
            if !window.setFrameAutosaveName("JunTone.MainWindow") {
                AppLog.persistence.warning("Main window frame autosave could not be configured")
            }
        }
    }
}
