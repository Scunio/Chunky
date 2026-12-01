import SwiftUI

#if os(iOS)
/// The reader's controls on iPhone and iPad float over the page in capsules, like the system
/// apps (Photos, Books): Liquid Glass on iOS 26, a thin material on earlier versions. The
/// reader isn't in a NavigationStack (it hides the status bar and the safe area by hand, see
/// `StatusBarControllingHost`), so the system toolbars can't draw them: these do the same.
extension View {
    /// A capsule of glass behind the content. `interactive` makes the glass react to touches;
    /// only for a capsule that is a single control, otherwise the whole group lights up when
    /// one of its buttons is pressed.
    @ViewBuilder
    func readerGlassCapsule(interactive: Bool = false) -> some View {
        // The glass APIs exist only in the iOS 26 SDK (Swift 6.2): older Xcodes, like the CI's,
        // build the material version.
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: .capsule)
        } else {
            materialCapsule
        }
        #else
        materialCapsule
        #endif
    }

    /// The reader's bottom bar: a capsule, or — with the thumbnails open — a taller dark
    /// rounded panel the capsule grows into.
    @ViewBuilder
    func readerFooterGlass(expanded: Bool) -> some View {
        if expanded {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                glassEffect(.regular.tint(.black.opacity(0.35)), in: .rect(cornerRadius: 28))
                    .environment(\.colorScheme, .dark)
            } else {
                background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .environment(\.colorScheme, .dark)
            }
            #else
            background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .environment(\.colorScheme, .dark)
            #endif
        } else {
            readerGlassCapsule()
        }
    }

    private var materialCapsule: some View {
        background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
    }
}

/// Groups the reader's glass capsules, so on iOS 26 they're rendered together and blend
/// when they come close. A plain container on earlier versions.
struct ReaderGlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}
#endif
