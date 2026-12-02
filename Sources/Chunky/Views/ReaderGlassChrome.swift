import SwiftUI

#if !os(tvOS)
/// The reader's controls on iPhone and iPad float over the page in capsules, like the system
/// apps (Photos, Books): Liquid Glass on iOS 26, a thin material on earlier versions. The
/// reader isn't in a NavigationStack (it hides the status bar and the safe area by hand, see
/// `StatusBarControllingHost`), so the system toolbars can't draw them: these do the same.
extension View {
    /// A capsule of glass behind the content. `interactive` makes the glass react to touches;
    /// only for a capsule that is a single control, otherwise the whole group lights up when
    /// one of its buttons is pressed. Tinted with the cover's colour when there is one
    /// (`readerTint`).
    func readerGlassCapsule(interactive: Bool = false) -> some View {
        modifier(ReaderGlassCapsule(interactive: interactive))
    }

    /// The reader's bottom bar: a capsule, or — with the thumbnails open — a taller dark
    /// rounded panel the capsule grows into.
    func readerFooterGlass(expanded: Bool) -> some View {
        modifier(ReaderFooterGlass(expanded: expanded))
    }
}

private struct ReaderGlassCapsule: ViewModifier {
    let interactive: Bool
    @Environment(\.readerTint) private var tint

    func body(content: Content) -> some View {
        // The glass APIs exist only in the iOS 26 SDK (Swift 6.2): older Xcodes, like the CI's,
        // build the material version.
        #if compiler(>=6.2)
        if #available(iOS 26, macOS 26, *) {
            let glass: Glass = tint.map { .regular.tint($0.opacity(0.35)) } ?? .regular
            content.glassEffect(interactive ? glass.interactive() : glass, in: .capsule)
        } else {
            materialCapsule(content)
        }
        #else
        materialCapsule(content)
        #endif
    }

    private func materialCapsule(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: Capsule())
            .background(tint.map { $0.opacity(0.25) } ?? .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
    }
}

private struct ReaderFooterGlass: ViewModifier {
    let expanded: Bool
    @Environment(\.readerTint) private var tint

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, macOS 26, *) {
            // One glass shape for both states, so the capsule *grows* into the panel instead of
            // cross-fading (and the content keeps its identity: the slider isn't rebuilt). A
            // corner radius of 28 clamps to a capsule at the bar's height.
            let glass: Glass = expanded
                ? .regular.tint((tint ?? .black).opacity(tint == nil ? 0.35 : 0.45))
                : (tint.map { .regular.tint($0.opacity(0.35)) } ?? .regular)
            content
                .glassEffect(glass, in: .rect(cornerRadius: 28))
                .transformEnvironment(\.colorScheme) { scheme in
                    if expanded { scheme = .dark }
                }
        } else {
            materialFooter(content)
        }
        #else
        materialFooter(content)
        #endif
    }

    @ViewBuilder
    private func materialFooter(_ content: Content) -> some View {
        if expanded {
            let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
            content.background(.ultraThinMaterial, in: shape)
                .background(tint.map { $0.opacity(0.3) } ?? .clear, in: shape)
                .environment(\.colorScheme, .dark)
        } else {
            content.readerGlassCapsule()
        }
    }
}

/// Groups the reader's glass capsules, so on iOS 26 they're rendered together and blend
/// when they come close. A plain container on earlier versions.
struct ReaderGlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26, macOS 26, *) {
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
