import SwiftUI

#if os(macOS)
/// Window-scoped keyDown monitor for the library grid (see the call site for why it isn't
/// `onKeyPress`/`onDeleteCommand`). Only the library window's own events, only while it's key,
/// never while a text view (search field, alert text field) is first responder.
struct LibraryGridKeyMonitor: NSViewRepresentable {
    enum Key { case delete, selectAll, escape }
    /// Returns true when the key was consumed.
    let onKey: (Key) -> Bool

    func makeNSView(context: Context) -> MonitoringView {
        let view = MonitoringView()
        view.onKey = onKey
        return view
    }

    func updateNSView(_ nsView: MonitoringView, context: Context) {
        nsView.onKey = onKey
    }

    final class MonitoringView: NSView {
        var onKey: ((Key) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
                return
            }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.handle(event) else { return event }
                return nil
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.isKeyWindow,
                  window.attachedSheet == nil else { return false }
            if window.firstResponder is NSText { return false }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let key: Key
            switch event.keyCode {
            case 51 where modifiers.isEmpty || modifiers == .command: key = .delete  // ⌫, ⌘⌫
            case 117 where modifiers.isEmpty: key = .delete                          // ⌦
            case 0 where modifiers == .command: key = .selectAll                     // ⌘A
            case 53 where modifiers.isEmpty: key = .escape
            default: return false
            }
            return onKey?(key) ?? false
        }
    }
}
#endif
