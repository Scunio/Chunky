import SwiftUI

/// "Proteggi con codice" / "Rimuovi protezione" asked from a context menu, the info sheet, the
/// tvOS detail screen or a bulk selection. Each host sets it and attaches `protectionFlow`.
struct ProtectionRequest: Identifiable {
    enum Kind { case protect, unprotect }
    let id = UUID()
    let kind: Kind
    let comics: [ComicEntity]
}

extension View {
    /// Carries out a `ProtectionRequest`:
    /// - protecting needs no unlock, only a passcode: the first time there is none, the passcode
    ///   setup opens first (without turning on the lock of the whole app);
    /// - removing a protection needs the protected comics unlocked: the gate opens first when
    ///   the session is locked.
    func protectionFlow(_ request: Binding<ProtectionRequest?>) -> some View {
        modifier(ProtectionFlowModifier(request: request))
    }
}

private struct ProtectionFlowModifier: ViewModifier {
    @Binding var request: ProtectionRequest?
    /// The request waiting on the passcode setup or the gate, presented as a sheet.
    @State private var pending: ProtectionRequest?
    @ObservedObject private var lock = ParentalLock.shared
    @ObservedObject private var protection = ProtectedComics.shared
    @Environment(\.managedObjectContext) private var context

    func body(content: Content) -> some View {
        content
            .onChange(of: request?.id) { _, _ in start() }
            .sheet(item: $pending) { pending in
                sheet(for: pending)
            }
            // The unlock may come from the gate in this sheet or from another window's gate.
            .onChange(of: protection.isUnlocked) { _, isUnlocked in
                guard isUnlocked, let waiting = pending, waiting.kind == .unprotect else { return }
                apply(waiting)
                pending = nil
            }
            // Like every other presentation, the sheet must not stay above the app's lock screen.
            .onReceive(lock.$isLocked.removeDuplicates().filter { $0 }) { _ in
                pending = nil
                request = nil
            }
    }

    private func start() {
        guard let request else { return }
        self.request = nil
        switch request.kind {
        case .protect:
            if lock.hasPasscode { apply(request) } else { pending = request }
        case .unprotect:
            if protection.isUnlocked { apply(request) } else { pending = request }
        }
    }

    private func apply(_ request: ProtectionRequest) {
        protection.setProtected(request.comics, request.kind == .protect)
        // `setProtected` may have assigned an `id` to an older row: saved with the comic's context.
        let saveContext = request.comics.first?.managedObjectContext ?? context
        try? saveContext.save()
    }

    @ViewBuilder
    private func sheet(for request: ProtectionRequest) -> some View {
        switch request.kind {
        case .protect:
            NavigationStack {
                Form {
                    PasscodeSetupSection(enablesAppLock: false) {
                        apply(request)
                        pending = nil
                    }
                }
                #if os(macOS)
                .formStyle(.grouped)
                #endif
                .navigationTitle("Imposta un codice")
                #if !os(tvOS)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Annulla") { pending = nil }
                    }
                }
                #endif
            }
            .sheetSized()
        case .unprotect:
            ParentalLockGateView(purpose: .protectedComics, onCancel: { pending = nil })
                .sheetSized()
        }
    }
}
