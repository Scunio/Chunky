#if os(iOS)
import SwiftUI
import UIKit

/// Turns off the zoom transition's drag and pinch to close while a page is zoomed: there, the
/// same gestures move around the page. `interactiveDismissDisabled` doesn't stop them.
///
/// The system's recognizers sit on the views between the reader and its window. The reader's own
/// ones are on the window itself or inside the reader, so neither is touched.
struct ReaderDismissDragBlock: UIViewRepresentable {
    let isBlocked: Bool

    func makeUIView(context: Context) -> BlockView { BlockView() }

    func updateUIView(_ view: BlockView, context: Context) {
        view.isBlocked = isBlocked
    }

    static func dismantleUIView(_ view: BlockView, coordinator: ()) {
        view.isBlocked = false
    }

    final class BlockView: UIView {
        var isBlocked = false {
            didSet { apply() }
        }
        /// Only these are turned back on: what the system had already disabled stays so.
        private var disabled: [UIGestureRecognizer] = []

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        /// A pinch that brings the page back to full size must not carry on into closing the
        /// reader, so nothing comes back on until the fingers are off the screen.
        private func release() {
            guard !isBlocked, !disabled.isEmpty else { return }
            if window?.gestureRecognizers?.contains(where: { $0.numberOfTouches > 0 }) == true {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.release() }
                return
            }
            disabled.forEach { $0.isEnabled = true }
            disabled = []
        }

        /// The swipe and parallax recognizers are pans. The pinch one is a UIKit class of its
        /// own, only recognizable by name; SwiftUI's own recognizers must stay on.
        private static func closes(_ recognizer: UIGestureRecognizer) -> Bool {
            recognizer is UIPanGestureRecognizer || recognizer is UIPinchGestureRecognizer
                || String(describing: type(of: recognizer)).contains("TransformGesture")
        }

        private func apply() {
            guard isBlocked else {
                release()
                return
            }
            var ancestor = superview
            while let view = ancestor, !(view is UIWindow) {
                for recognizer in view.gestureRecognizers ?? [] where recognizer.isEnabled && Self.closes(recognizer) {
                    recognizer.isEnabled = false
                    disabled.append(recognizer)
                }
                ancestor = view.superview
            }
        }
    }
}
#endif
