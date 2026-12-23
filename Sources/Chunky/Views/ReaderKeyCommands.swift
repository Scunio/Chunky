#if os(iOS)
import SwiftUI
import UIKit

/// Page turning from a hardware keyboard, a presenter remote or a page-turner pedal (which all
/// pair as keyboards).
///
/// UIKit key commands on a first-responder view, not SwiftUI's `onKeyPress` or
/// `keyboardShortcut`: on iPad the system keeps the arrows and Page Up / Page Down for focus
/// movement and scrolling unless a command asks for priority, which only `UIKeyCommand` can.
/// Measured in the simulator: with `onKeyPress` no key turned the page, with
/// `keyboardShortcut` only Space did.
struct ReaderKeyCommands: UIViewRepresentable {
    enum Key {
        case left, right, forward, backward
    }

    /// False while something with its own keyboard handling is on screen.
    let isActive: Bool
    let onKey: (Key) -> Void

    /// Every input listened for. Anything that isn't an arrow or Page Up moves forward.
    static let inputs = [
        UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow,
        UIKeyCommand.inputPageUp, UIKeyCommand.inputPageDown, " "
    ]

    static func key(for input: String?) -> Key {
        switch input {
        case UIKeyCommand.inputLeftArrow: .left
        case UIKeyCommand.inputRightArrow: .right
        case UIKeyCommand.inputPageUp: .backward
        default: .forward
        }
    }

    func makeUIView(context: Context) -> KeyView { KeyView() }

    func updateUIView(_ view: KeyView, context: Context) {
        view.onKey = onKey
        view.isActive = isActive
    }

    final class KeyView: UIView {
        var onKey: ((Key) -> Void)?
        var isActive = true {
            didSet { if isActive != oldValue { updateFirstResponder() } }
        }

        override var canBecomeFirstResponder: Bool { isActive }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateFirstResponder()
        }

        private func updateFirstResponder() {
            // Next turn of the run loop: at this point the presentation that hid or showed the
            // overlay may still be holding the responder.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                if self.isActive { self.becomeFirstResponder() } else if self.isFirstResponder { self.resignFirstResponder() }
            }
        }

        override var keyCommands: [UIKeyCommand]? {
            guard isActive else { return [] }
            return ReaderKeyCommands.inputs.map { input in
                let command = UIKeyCommand(input: input, modifierFlags: [], action: #selector(handle(_:)))
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
        }

        @objc private func handle(_ command: UIKeyCommand) {
            onKey?(ReaderKeyCommands.key(for: command.input))
        }
    }
}
#endif
