import SwiftUI

/// Views like SettingsView/ColorThemeView/ParentalLockSettingsView are designed to be
/// pushed into an existing NavigationView (which already offers a back button). When they're
/// presented on their own in a sheet (e.g. from the reader's Tools menu) an explicit way to
/// close them is needed.
extension View {
    func toolbarDoneButton(action: @escaping () -> Void) -> some View {
        #if os(tvOS)
        // tvOS's navigation bar crams toolbar buttons against the centered title in a
        // compact sheet, so views that need a close affordance there draw their own
        // (AccountsView's header) — adding this on top would only duplicate it.
        self
        #else
        toolbar {
            ToolbarItem(placement: .confirmationAction) {
                SheetCloseButton(action: action)
            }
        }
        #endif
    }
}

/// How a sheet with nothing to confirm closes: the system's round X on iOS 26 (one gesture
/// everywhere instead of "Chiudi" here and "Fatto" there), "Fatto" before. Esc closes it too,
/// as Mac users expect (and an iPad with a hardware keyboard, the same way).
struct SheetCloseButton: View {
    let action: () -> Void

    var body: some View {
        closeButton
            #if !os(tvOS)
            .keyboardShortcut(.cancelAction)
            #endif
    }

    @ViewBuilder
    private var closeButton: some View {
        #if compiler(>=6.2) && !os(tvOS)
        if #available(iOS 26, macOS 26, *) {
            Button(role: .close, action: action)
        } else {
            Button("Fatto", action: action)
        }
        #else
        Button("Fatto", action: action)
        #endif
    }
}
