import SwiftUI

/// The purchase screen as pushed from a gated row.
struct ProDestination: View {
    var body: some View {
        #if os(tvOS)
        TVPopsOnMenu { ProView() }
        #else
        ProView()
        #endif
    }
}

/// A Settings toggle for a Pro feature. With Pro it is a plain toggle; without, a row with the
/// badge that opens the purchase screen and leaves the stored preference alone.
struct ProGatedToggle<Title: View>: View {
    @Binding var isOn: Bool
    /// Where the screen can't be pushed (the Mac's Settings window selects its own panel).
    var openPro: (() -> Void)?
    @ViewBuilder let label: () -> Title
    @ObservedObject private var pro = ProStore.shared

    var body: some View {
        if pro.isPro {
            Toggle(isOn: $isOn, label: label)
        } else if let openPro {
            Button(action: openPro) { lockedRow.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pro.locked")
        } else {
            NavigationLink(destination: ProDestination()) { lockedRow }
                .accessibilityIdentifier("pro.locked")
        }
    }

    private var lockedRow: some View {
        HStack {
            label()
            Spacer()
            ProBadge()
        }
    }
}

#if !os(tvOS)
/// The statistics, or the purchase screen without Pro.
struct ReadingStatsGate: View {
    @ObservedObject private var pro = ProStore.shared

    var body: some View {
        if StatisticsGate.isShown(isPro: pro.isPro) {
            ReadingStatsView()
        } else {
            ProView()
        }
    }
}
#endif

#if os(tvOS)
/// The new-server form, or the purchase screen past the free limit. Decided when the screen is
/// opened: saving the first server must not swap the form for the purchase screen on its way out.
struct AddAccountGate: View {
    let kind: RemoteAccountKind
    @State private var isAllowed: Bool

    init(kind: RemoteAccountKind, isAllowed: Bool) {
        self.kind = kind
        _isAllowed = State(initialValue: isAllowed)
    }

    var body: some View {
        if isAllowed {
            AddAccountView(initialKind: kind)
        } else {
            ProDestination()
        }
    }
}
#endif
