#if os(iOS)
import SwiftUI

/// The reader's padlock. While locked a tap in the middle shows only a button to unlock, for a
/// few seconds, so the title and page bar don't come back by accident.
extension ReaderContentView {
    var controlsLockButton: some View {
        Button(action: lockControls) {
            Image(systemName: "lock")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("Blocca controlli"))
    }

    /// At the top center, above the page: the page-turn zones leave that band alone
    /// (`unlockButtonBottom`).
    var unlockButton: some View {
        VStack {
            Button(action: unlockControls) {
                Image(systemName: "lock.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(.black.opacity(0.6), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Sblocca controlli"))
            .padding(.top, PlatformSafeArea.statusBarHeight + 8)
            Spacer()
        }
        .transition(.opacity)
    }

    var unlockButtonBottom: CGFloat {
        isControlsLocked && isUnlockButtonVisible ? PlatformSafeArea.statusBarHeight + 60 : 0
    }

    func lockControls() {
        isControlsLocked = true
        withAnimation(.easeInOut(duration: 0.22)) {
            isControlsVisible = false
            isThumbnailStripPresented = false
        }
        // Shown right away, so it's clear how to get back.
        showUnlockButton(true)
    }

    private func unlockControls() {
        unlockButtonHideWork?.cancel()
        isControlsLocked = false
        withAnimation(.easeInOut(duration: 0.22)) {
            isUnlockButtonVisible = false
            isControlsVisible = true
        }
    }

    func showUnlockButton(_ visible: Bool) {
        unlockButtonHideWork?.cancel()
        withAnimation(.easeInOut(duration: 0.22)) { isUnlockButtonVisible = visible }
        guard visible else { return }
        let work = DispatchWorkItem {
            withAnimation(.easeInOut(duration: 0.3)) { isUnlockButtonVisible = false }
        }
        unlockButtonHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }
}
#endif
