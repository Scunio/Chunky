import SwiftUI
#if os(macOS)
import AppKit
#endif

#if os(iOS)
import UIKit

extension UIResponder {
    /// Walks the responder chain up to the nearest enclosing `UIViewController`.
    var owningViewController: UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let viewController = current as? UIViewController { return viewController }
            responder = current.next
        }
        return nil
    }
}

extension UIView {
    /// True while a sheet, popover, full-screen cover or alert is presented *from* this
    /// view's own hosting view controller. All the reader's gesture relays (`TapZoneRelay`,
    /// `ZoomGestureRelayView`, `SpreadZoomGestureRelayView`, `WindowPanRelayView`) attach
    /// their recognizers directly to the window — see the comment on `PageTapZones` —
    /// specifically so they keep receiving touches regardless of what SwiftUI view currently
    /// sits on top of the hit-test. That's also the problem: without this check they *also*
    /// act on a touch meant to dismiss a presented sheet (tapping outside Settings, say),
    /// turning the page or toggling controls underneath at the same time the sheet closes.
    ///
    /// Deliberately anchored to *this view's own* hosting view controller
    /// (`owningViewController`), not the window's `rootViewController`: on iOS the reader
    /// itself is shown via `.fullScreenCover` (see `LibraryView`), i.e. it IS a presented
    /// view controller, so `rootViewController.presentedViewController` is non-nil for the
    /// reader's entire lifetime — a check anchored there would have permanently disabled
    /// every one of these gesture relays the moment the reader opened. Anchoring to the
    /// view's own hosting controller instead asks only "is something presented *from the
    /// reader*," which is the actual question.
    var hasPresentationAbove: Bool {
        owningViewController?.presentedViewController != nil
    }
}
#endif

#if os(iOS)
/// Tap zones to change page: two side thirds (forward/back) and a central band to show/hide
/// the controls, or — in "one-handed" mode — the whole left/right side (no central band, to
/// stay comfortable with the thumb across the full screen).
///
/// Not three `Color.clear` overlaid on the content with `.contentShape` +
/// `simultaneousGesture` (previous version): for UIKit's hit-testing, whoever is on top in a
/// ZStack always wins the initial touch, regardless of `simultaneousGesture` — which arbitrates
/// between SwiftUI gestures on the same view, it doesn't pass touches through to a sibling
/// `UIViewRepresentable` underneath (the pager, the zoom scroll view). Verified live with logs
/// on `touchesBegan`: zero touches reached the real content, not even a simple tap.
///
/// Here instead — as `ReaderViewController.handleTap` does in Aidoku
/// (github.com/Aidoku/Aidoku/blob/main/iOS/UI/Reader/ReaderViewController.swift) — there's a
/// single `UITapGestureRecognizer`, and the touched zone (left/center/right/corners) is
/// computed from the touch coordinates instead of having one view per zone. Hooked onto the
/// `window` rather than this view (`hitTest` always `nil`, never on top of the hit-test): the
/// `window` is an ancestor of whatever view gets hit by the hit-test, so it receives the touch
/// regardless — the same technique already used for two-finger brightness and for
/// pinch/pan/double-tap in `ZoomableImageView`.
///
/// The accessibility labels stay SwiftUI (`allowsHitTesting(false)`, so they don't interfere
/// with the hit-test): VoiceOver navigates the view tree independently of normal touch
/// hit-testing.
struct PageTapZones: View {
    let oneHanded: Bool
    /// In "one-handed" mode, swaps which side (left/right) goes forward and which goes
    /// back: handy to adapt to right/left hand or to how the phone is held.
    let oneHandedReversed: Bool
    let hotCorners: Bool
    /// With no zones (tap page-turn disabled): any touch shows/hides the controls, as in
    /// the original app.
    let zonesEnabled: Bool
    /// In manga the left side is the one that *advances*: only needed for the
    /// accessibility labels, since the actual direction reversal already happens in `step`.
    let rightToLeft: Bool
    /// Height of the control bars when visible, at the top and bottom: within those bands
    /// the touch belongs to the controls, not to the page zones. Without this, a touch on
    /// the empty part of the bar (to the right or left of the title) fell into the side
    /// zone underneath and advanced or went back a page in the comic.
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    /// A modal card is up over the page: the page takes no input at all.
    var isSuspended: Bool = false
    /// True while the page is zoomed in: previous/next taps are suspended while zoomed, the
    /// same way swipe-to-turn-page already is (see `ReaderView.programmaticPager`'s
    /// `isInteractiveSwipe`/`discreteSwipeCatcher`) — the turn zones sit over content the
    /// user may be panning or double-tapping back out of, not over "the page" as such.
    var isZoomed: Bool = false
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onToggleControls: () -> Void
    /// Active corners with "Hot corners": top left exits the reader, top right opens
    /// settings, bottom right toggles double page.
    let onExit: () -> Void
    let onOpenSettings: () -> Void
    let onToggleDoublePage: () -> Void

    var body: some View {
        TapZoneRelay(
            oneHanded: oneHanded,
            oneHandedReversed: oneHandedReversed,
            rightToLeft: rightToLeft,
            hotCorners: hotCorners,
            zonesEnabled: zonesEnabled,
            isZoomed: isZoomed,
            topInset: topInset,
            bottomInset: bottomInset,
            isSuspended: isSuspended,
            onPrevious: onPrevious,
            onNext: onNext,
            onToggleControls: onToggleControls,
            onExit: onExit,
            onOpenSettings: onOpenSettings,
            onToggleDoublePage: onToggleDoublePage
        )
        .overlay(accessibilityOverlay)
    }

    /// Only labels/actions for VoiceOver, invisible to normal touches: the real zones (with
    /// the same dimensions, see `PageTapZoneGeometry`) are computed by `TapZoneRelay`.
    @ViewBuilder
    private var accessibilityOverlay: some View {
        if zonesEnabled && !isSuspended {
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    if hotCorners {
                        accessibilityZone(label: "Esci dalla lettura", action: onExit)
                            .frame(width: PageTapZoneGeometry.cornerSize, height: PageTapZoneGeometry.cornerSize)
                        accessibilityZone(label: "Impostazioni", action: onOpenSettings)
                            .frame(width: PageTapZoneGeometry.cornerSize, height: PageTapZoneGeometry.cornerSize)
                            .position(x: proxy.size.width - PageTapZoneGeometry.cornerSize / 2, y: PageTapZoneGeometry.cornerSize / 2)
                        accessibilityZone(label: "Doppia pagina", action: onToggleDoublePage)
                            .frame(width: PageTapZoneGeometry.cornerSize, height: PageTapZoneGeometry.cornerSize)
                            .position(
                                x: proxy.size.width - PageTapZoneGeometry.cornerSize / 2,
                                y: proxy.size.height - PageTapZoneGeometry.cornerSize / 2
                            )
                    }
                    // The widths here must mirror the ones used by `TapZoneRelay` for the
                    // real hit-testing (see `PageTapZoneGeometry.action`): in one-handed
                    // mode the two sides do the same action (no asymmetry); otherwise the
                    // wide zone follows whichever side is "forward" in reading order — on
                    // the right normally, on the left with RTL reading.
                    let leftWidth = oneHanded
                        ? PageTapZoneGeometry.unifiedSideWidth(for: proxy.size.width)
                        : (rightToLeft ? PageTapZoneGeometry.forwardSideWidth(for: proxy.size.width) : PageTapZoneGeometry.backSideWidth(for: proxy.size.width))
                    let rightWidth = oneHanded
                        ? PageTapZoneGeometry.unifiedSideWidth(for: proxy.size.width)
                        : (rightToLeft ? PageTapZoneGeometry.backSideWidth(for: proxy.size.width) : PageTapZoneGeometry.forwardSideWidth(for: proxy.size.width))
                    let verticalInset: CGFloat = hotCorners ? PageTapZoneGeometry.cornerSize : 0
                    let bandHeight = proxy.size.height - verticalInset * 2
                    accessibilityZone(label: previousOrSharedLabel, action: oneHanded ? oneHandedAction : onPrevious)
                        .frame(width: leftWidth, height: bandHeight)
                        .position(x: leftWidth / 2, y: verticalInset + bandHeight / 2)
                    accessibilityZone(label: nextOrSharedLabel, action: oneHanded ? oneHandedAction : onNext)
                        .frame(width: rightWidth, height: bandHeight)
                        .position(x: proxy.size.width - rightWidth / 2, y: verticalInset + bandHeight / 2)
                    accessibilityZone(label: "Mostra o nascondi i controlli", action: onToggleControls)
                        .frame(width: max(proxy.size.width - leftWidth - rightWidth, 0), height: bandHeight)
                        .position(x: leftWidth + max(proxy.size.width - leftWidth - rightWidth, 0) / 2, y: verticalInset + bandHeight / 2)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private var oneHandedAction: () -> Void { oneHandedReversed ? onPrevious : onNext }
    @available(*, deprecated, renamed: "oneHandedAction")
    private var sharedAction: () -> Void { oneHandedAction }
    /// `onPrevious`/`onNext` are the left zone and the right one: in manga the left is the
    /// one that moves forward, so the labels must be swapped.
    private var previousLabel: String { rightToLeft ? "Pagina successiva" : "Pagina precedente" }
    private var nextLabel: String { rightToLeft ? "Pagina precedente" : "Pagina successiva" }
    private var oneHandedLabel: String { oneHandedReversed ? previousLabel : nextLabel }
    @available(*, deprecated, renamed: "oneHandedLabel")
    private var sharedLabel: String { oneHandedLabel }
    private var previousOrSharedLabel: String { oneHanded ? oneHandedLabel : previousLabel }
    private var nextOrSharedLabel: String { oneHanded ? oneHandedLabel : nextLabel }

    private func accessibilityZone(label: String, action: @escaping () -> Void) -> some View {
        Color.clear
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            // `label` is an Italian source key: the `String` overload would read it verbatim
            // whatever the app language — VoiceOver always said "Pagina successiva".
            .accessibilityLabel(AppLocalization.localizedString(label, comment: "Page turn zone"))
            .accessibilityAction(.default, action)
    }
}

/// Zone geometry, shared between `TapZoneRelay` (which decides the action from a real touch)
/// and `PageTapZones`'s accessibility overlay (which must position the same rectangles): a
/// single source of truth, otherwise VoiceOver and the real touch risk getting out of sync.
enum PageTapZoneGeometry {
    static let cornerSize: CGFloat = 88

    /// "Back" zone: narrower, as in Kindle-style readers — you go back far less often than
    /// you go forward, so a wide zone here only increases accidental touches that return to
    /// the previous page instead of opening the controls.
    static func backSideWidth(for totalWidth: CGFloat) -> CGFloat {
        min(totalWidth * 0.11, 55)
    }

    /// "Forward" zone: wider than the back zone, for the same reason in reverse. The same
    /// cap (90pt) as before the asymmetry, not any wider: verified live that a higher cap
    /// (120pt) ends up covering the "···" button on the top toolbar, which without
    /// `hotCorners` active has no vertical exclusion — a touch there also advanced the page.
    static func forwardSideWidth(for totalWidth: CGFloat) -> CGFloat {
        min(totalWidth * 0.18, 90)
    }

    /// "One-handed" mode: both sides do the same action (see `oneHandedAction` in
    /// `PageTapZones`), so the forward/back asymmetry doesn't make sense here — one side
    /// isn't "more forward" than the other, they're the exact same action duplicated for
    /// thumb convenience. Fixed width, as before the asymmetric zones were introduced.
    static func unifiedSideWidth(for totalWidth: CGFloat) -> CGFloat {
        min(totalWidth * 0.18, 90)
    }

    @available(*, deprecated, renamed: "unifiedSideWidth")
    static func oneHandedSideWidth(for totalWidth: CGFloat) -> CGFloat {
        unifiedSideWidth(for: totalWidth)
    }

    enum Action {
        case previous, next, toggleControls, exit, openSettings, toggleDoublePage
    }

    /// The settings that decide the zone map, gathered together: they always travel all
    /// together from the reader down to `action(at:in:options:)`, and passing them one by
    /// one just meant seven positional parameters easy to mix up with each other.
    struct Options {
        var oneHanded: Bool
        var oneHandedReversed: Bool
        var rightToLeft: Bool
        var hotCorners: Bool
        var zonesEnabled: Bool
        /// Bands occupied by the control bars when visible — see
        /// `PageTapZones.topInset`.
        var topInset: CGFloat = 0
        var bottomInset: CGFloat = 0
        /// A modal card is up: the page takes no input at all.
        var isSuspended: Bool = false
    }

    static func isInControlBand(_ point: CGPoint, in size: CGSize, options: Options) -> Bool {
        point.y < options.topInset || point.y > size.height - options.bottomInset
    }

    /// Gate for the window-level zoom gestures (pinch/pan/double tap): `windowPoint` is in window
    /// coordinates, the same reference as headerHeight/footerHeight and `TapZoneRelay` (the reader
    /// fills the window).
    static func allowsPageGesture(at windowPoint: CGPoint, windowSize: CGSize, options: Options) -> Bool {
        !options.isSuspended && !isInControlBand(windowPoint, in: windowSize, options: options)
    }

    static func action(at point: CGPoint, in size: CGSize, options: Options) -> Action? {
        guard !options.isSuspended else { return nil }
        let oneHanded = options.oneHanded
        let oneHandedReversed = options.oneHandedReversed
        let rightToLeft = options.rightToLeft
        let hotCorners = options.hotCorners
        let zonesEnabled = options.zonesEnabled
        guard size.width > 0, size.height > 0 else { return nil }
        // Control bands: the touch belongs to the controls (or to no one, if it falls on the
        // empty part of the bar), never to the page zones. Before the active corners, which
        // would otherwise end up underneath the top bar.
        if isInControlBand(point, in: size, options: options) { return nil }
        guard zonesEnabled else { return .toggleControls }

        if hotCorners {
            if point.x <= cornerSize, point.y <= cornerSize { return .exit }
            if point.x >= size.width - cornerSize, point.y <= cornerSize { return .openSettings }
            if point.x >= size.width - cornerSize, point.y >= size.height - cornerSize { return .toggleDoublePage }
        }

        let verticalInset: CGFloat = hotCorners ? cornerSize : 0
        guard point.y >= verticalInset, point.y <= size.height - verticalInset else { return nil }

        if oneHanded {
            // Both sides call the same closure (see `oneHandedAction`): there's no "forward"
            // side and "back" side to make asymmetric, they're the same action.
            let sideWidth = unifiedSideWidth(for: size.width)
            let oneHandedAction: Action = oneHandedReversed ? .previous : .next
            if point.x <= sideWidth { return oneHandedAction }
            if point.x >= size.width - sideWidth { return oneHandedAction }
            return .toggleControls
        }

        // `onPrevious`/`onNext` are tied to left/right regardless of `rightToLeft` (whoever
        // implements them, `ReaderPagination.step`, already reverses the direction for
        // manga) — here only WHICH side is "forward" in reading order changes, and
        // therefore which one gets the wide zone: on the right normally, on the left when
        // reading is RTL.
        let leftWidth = rightToLeft ? forwardSideWidth(for: size.width) : backSideWidth(for: size.width)
        let rightWidth = rightToLeft ? backSideWidth(for: size.width) : forwardSideWidth(for: size.width)

        if point.x <= leftWidth {
            return .previous
        }
        if point.x >= size.width - rightWidth {
            return .next
        }
        return .toggleControls
    }
}

private struct TapZoneRelay: UIViewRepresentable {
    let oneHanded: Bool
    let oneHandedReversed: Bool
    let rightToLeft: Bool
    let hotCorners: Bool
    let zonesEnabled: Bool
    let isZoomed: Bool
    let topInset: CGFloat
    let bottomInset: CGFloat
    let isSuspended: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onToggleControls: () -> Void
    let onExit: () -> Void
    let onOpenSettings: () -> Void
    let onToggleDoublePage: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> RelayView {
        let view = RelayView()
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ view: RelayView, context: Context) {
        context.coordinator.oneHanded = oneHanded
        context.coordinator.oneHandedReversed = oneHandedReversed
        context.coordinator.rightToLeft = rightToLeft
        context.coordinator.hotCorners = hotCorners
        context.coordinator.zonesEnabled = zonesEnabled
        context.coordinator.isZoomed = isZoomed
        context.coordinator.topInset = topInset
        context.coordinator.bottomInset = bottomInset
        context.coordinator.isSuspended = isSuspended
        context.coordinator.onPrevious = onPrevious
        context.coordinator.onNext = onNext
        context.coordinator.onToggleControls = onToggleControls
        context.coordinator.onExit = onExit
        context.coordinator.onOpenSettings = onOpenSettings
        context.coordinator.onToggleDoublePage = onToggleDoublePage
    }

    /// Never intercepts hit-testing (see the comment on `PageTapZones` above): its
    /// recognizer, hooked onto the window in `didMoveToWindow`, receives every touch anyway
    /// because the window is an ancestor of whatever view gets hit by the hit-test.
    final class RelayView: UIView {
        weak var coordinator: Coordinator?
        private weak var recognizer: UITapGestureRecognizer?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let recognizer {
                recognizer.view?.removeGestureRecognizer(recognizer)
                self.recognizer = nil
            }
            guard let window, let coordinator else { return }
            coordinator.relayView = self
            let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTap(_:)))
            tap.delegate = coordinator
            tap.cancelsTouchesInView = false
            window.addGestureRecognizer(tap)
            recognizer = tap
        }

        deinit {
            if let recognizer {
                recognizer.view?.removeGestureRecognizer(recognizer)
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var relayView: UIView?
        var oneHanded = false
        var oneHandedReversed = false
        var rightToLeft = false
        var hotCorners = false
        var zonesEnabled = true
        var isZoomed = false
        var topInset: CGFloat = 0
        var bottomInset: CGFloat = 0
        var isSuspended = false
        var onPrevious: () -> Void = {}
        var onNext: () -> Void = {}
        var onToggleControls: () -> Void = {}
        var onExit: () -> Void = {}
        var onOpenSettings: () -> Void = {}
        var onToggleDoublePage: () -> Void = {}

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }

        /// This single tap (1 tap required) and `ZoomGestureRelayView`'s double tap-to-zoom (2
        /// taps required) are separate recognizers on the same window: without disambiguation,
        /// this one fires immediately on the very first touch of a double-tap-to-zoom gesture,
        /// which meant every double-tap-to-zoom also fired one (sometimes two) calls to
        /// `onNext`/`onPrevious` — the "jumps ahead pages" bug.
        ///
        /// The obvious fix, `shouldRequireFailureOf`, makes this recognizer wait out the whole
        /// system multi-tap timeout on *every* single tap, not just ambiguous ones — noticeably
        /// more sluggish than Photos (measured, tried it first). So instead disambiguation is
        /// hand-rolled here, with our own short window: on a tap, the action is scheduled after
        /// `doubleTapWindow` instead of firing right away; if a second tap lands nearby before
        /// that fires, it's assumed to be turning into a double tap, so the pending action is
        /// dropped and the real `ZoomGestureRelayView` double-tap recognizer (unaffected by any
        /// of this, running with its own normal timing) is the one that ends up handling it.
        private var pendingAction: (() -> Void)?
        private var pendingTapPoint: CGPoint?
        /// Bumped every time a pending action is dropped or fired, so the corresponding
        /// `asyncAfter` closure below can tell it's stale and no-op instead of double-firing.
        private var pendingToken = 0
        // A deliberate double-tap-to-zoom is normally well under this (people who mean to
        // double-tap do it fast); a real navigation double-tap (two separate, unrelated taps
        // that happen to land close together) tends to be slower. Tightened from an initial
        // 0.25s, which still read as noticeably laggier than Photos.
        private let doubleTapWindow: TimeInterval = 0.18
        /// Taps further apart than this can't be the two halves of one double tap (mirrors the
        /// system recognizer's own proximity requirement): treat the first as a genuine single
        /// tap right away instead of waiting the window out for nothing.
        private let doubleTapMaxDistance: CGFloat = 60

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard let relayView, relayView.window != nil, !relayView.hasPresentationAbove else { return }
            if isSuspended {
                // Also drops a pending show/hide-controls from a tap just before the card appeared.
                pendingAction = nil
                pendingTapPoint = nil
                pendingToken += 1
                return
            }
            let point = recognizer.location(in: relayView)
            guard relayView.bounds.contains(point) else { return }

            let zoneOptions = PageTapZoneGeometry.Options(
                oneHanded: oneHanded,
                oneHandedReversed: oneHandedReversed,
                rightToLeft: rightToLeft,
                hotCorners: hotCorners,
                zonesEnabled: zonesEnabled,
                topInset: topInset,
                bottomInset: bottomInset,
                isSuspended: isSuspended
            )
            let action = PageTapZoneGeometry.action(at: point, in: relayView.bounds.size, options: zoneOptions)

            // The page-turn zones are excluded from double-tap-to-zoom entirely (see the
            // matching check in `ZoomableImageView.Coordinator.handleDoubleTap`): a tap
            // landing there can never be the start of a real zoom gesture, so there's nothing
            // to disambiguate and no reason to hold it back — it fires immediately, exactly
            // as page-turning always did before double-tap-to-zoom existed.
            //
            // While already zoomed in, though, page-turn taps are suspended instead (see
            // `PageTapZones.isZoomed`) rather than firing immediately: zoom-out is still
            // reachable there via double tap (`handleDoubleTap`'s zoom-out branch isn't
            // zone-restricted), and without this an accidental double-tap-to-zoom-out inside
            // a turn zone would also fire two immediate page turns on top of the zoom-out —
            // three effects from one gesture. Swipe-to-turn-page is suspended the same way
            // while zoomed (`isInteractiveSwipe`/`discreteSwipeCatcher`); this keeps taps
            // consistent with that.
            if action == .previous || action == .next {
                guard !isZoomed else { return }
                let stale = pendingAction
                pendingAction = nil
                pendingTapPoint = nil
                pendingToken += 1
                stale?()
                if action == .previous { onPrevious() } else { onNext() }
                return
            }

            if let pendingTapPoint, distance(point, pendingTapPoint) <= doubleTapMaxDistance {
                // Second tap of what's turning into a double tap: let the zoom recognizer take
                // it from here, this one stays silent.
                pendingAction = nil
                self.pendingTapPoint = nil
                pendingToken += 1
                return
            }
            // An unrelated tap arrived while one was still pending (too far away to be its
            // double-tap partner): that one was a genuine single tap all along, run it now
            // rather than making it wait needlessly.
            let stale = pendingAction
            pendingAction = nil
            pendingTapPoint = nil
            pendingToken += 1
            stale?()

            guard let action else { return }

            let fire: () -> Void = { [weak self] in
                switch action {
                case .previous: self?.onPrevious()
                case .next: self?.onNext()
                case .toggleControls: self?.onToggleControls()
                case .exit: self?.onExit()
                case .openSettings: self?.onOpenSettings()
                case .toggleDoublePage: self?.onToggleDoublePage()
                }
            }
            pendingAction = fire
            pendingTapPoint = point
            let token = pendingToken
            DispatchQueue.main.asyncAfter(deadline: .now() + doubleTapWindow) { [weak self] in
                guard let self, self.pendingToken == token else { return }
                self.pendingAction = nil
                self.pendingTapPoint = nil
                fire()
            }
        }

        private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            hypot(a.x - b.x, a.y - b.y)
        }
    }
}
#else
/// Tap/click zones to change page: two side thirds (forward/back) and a central band to
/// show/hide the controls, or — in "one-handed" mode — the whole left/right side.
///
/// Here three `Color.clear` with `.contentShape` + `simultaneousGesture` remain: the
/// hit-testing problem for which the iOS version was rewritten (see above) arises from the
/// competition with `TabView(.page)`/`UIPageViewController` and with the zoom
/// `UIScrollView` of `ZoomableImageView` — neither exists on macOS, where the pager isn't
/// touch-scrolled and `PageView`'s zoom stays on SwiftUI's `MagnificationGesture` within the
/// same hierarchy. So there's no equivalent reason to abandon the simple approach.
struct PageTapZones: View {
    let oneHanded: Bool
    /// In "one-handed" mode, swaps which side (left/right) goes forward and which goes
    /// back: handy to adapt to right/left hand or to how the phone is held.
    let oneHandedReversed: Bool
    let hotCorners: Bool
    /// In manga the left side is the one that *advances*: only needed for the
    /// accessibility labels, since the actual direction reversal already happens in `step`.
    let rightToLeft: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onToggleControls: () -> Void
    /// Active corners with "Hot corners": top left exits the reader, top right opens
    /// settings, bottom right toggles double page.
    let onExit: () -> Void
    let onOpenSettings: () -> Void
    let onToggleDoublePage: () -> Void

    var body: some View {
        GeometryReader { proxy in
            if hotCorners {
                // Non-overlapping rows (rather than a ZStack): two overlapping tap zones
                // would both use simultaneousGesture and would both fire on the same touch.
                VStack(spacing: 0) {
                    HStack {
                        zone(label: "Esci dalla lettura", action: onExit)
                            .frame(width: 88, height: 88)
                        Spacer()
                        zone(label: "Impostazioni", action: onOpenSettings)
                            .frame(width: 88, height: 88)
                    }
                    mainZones(proxy: proxy)
                    HStack {
                        Spacer()
                        zone(label: "Doppia pagina", action: onToggleDoublePage)
                            .frame(width: 88, height: 88)
                    }
                }
            } else {
                mainZones(proxy: proxy)
            }
        }
    }

    @ViewBuilder
    private func mainZones(proxy: GeometryProxy) -> some View {
        if oneHanded {
            // Left and right do the same action (the thumb doesn't need to aim at the exact
            // edge): which one, oneHandedReversed decides. Central band for the controls,
            // as in normal mode.
            let oneHandedAction = oneHandedReversed ? onPrevious : onNext
            let oneHandedLabel = oneHandedReversed ? previousLabel : nextLabel
            HStack(spacing: 0) {
                zone(label: oneHandedLabel, action: oneHandedAction)
                    .frame(width: min(proxy.size.width * 0.18, 90))
                zone(label: "Mostra o nascondi i controlli", action: onToggleControls)
                zone(label: oneHandedLabel, action: oneHandedAction)
                    .frame(width: min(proxy.size.width * 0.18, 90))
            }
        } else {
            HStack(spacing: 0) {
                zone(label: previousLabel, action: onPrevious)
                    .frame(width: min(proxy.size.width * 0.18, 90))
                zone(label: "Mostra o nascondi i controlli", action: onToggleControls)
                zone(label: nextLabel, action: onNext)
                    .frame(width: min(proxy.size.width * 0.18, 90))
            }
        }
    }

    /// `onPrevious`/`onNext` are the left zone and the right one: in manga the left is the
    /// one that moves forward, so the labels must be swapped.
    private var previousLabel: String { rightToLeft ? "Pagina successiva" : "Pagina precedente" }
    private var nextLabel: String { rightToLeft ? "Pagina precedente" : "Pagina successiva" }

    /// Explicit label and trait: the zone is a `Color.clear`, so without these VoiceOver
    /// would have no way to turn the page (and automated tests no target).
    private func zone(label: String, action: @escaping () -> Void) -> some View {
        // simultaneousGesture, not .onTapGesture: the latter claims the touch exclusively,
        // preventing the underlying swipe from working at all.
        Color.clear
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded(action))
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(AppLocalization.localizedString(label, comment: "Page turn zone"))
    }
}
#endif

#if os(macOS)
/// macOS click zones to turn the page, attached as a *gesture on the pager itself* instead
/// of the transparent views `PageTapZones` lays over it. Those views sat on top of the page in
/// the hit-test, so the page's own double-click-to-zoom and pinch (`PageView`) never received
/// a single event on the Mac. Here the page stays the hit-test target and this
/// `SpatialTapGesture` runs simultaneously from the parent, picking the zone from the click
/// location (same idea as the iOS `TapZoneRelay`).
///
/// Side zones fire immediately (and are suspended while the page is zoomed, as on iOS). The
/// central zone (show/hide the controls) waits a short moment and is dropped if a second click
/// lands nearby — that click is a double-click to zoom, not two toggles.
///
/// No "one-handed" mode here: it's a thumb affordance for phones, meaningless with a pointer.
struct PageClickZones: ViewModifier {
    let zonesEnabled: Bool
    let hotCorners: Bool
    let rightToLeft: Bool
    let isZoomed: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onToggleControls: () -> Void
    let onExit: () -> Void
    let onOpenSettings: () -> Void
    let onToggleDoublePage: () -> Void

    /// Smaller than iOS's 88pt finger-sized corners: a pointer is precise.
    static let cornerSize: CGFloat = 60

    /// Hint color, matching the reader chrome over the page background.
    var hintColor: Color = .white
    /// When both edges share one action (see `EdgeTapBehavior`): true if it turns leftward.
    /// Both hover arrows then point that way. `nil` in the standard layout.
    var sharedActionMovesLeft: Bool?
    /// Every pointer movement over the page, for the reader's mouse-idle chrome auto-hide.
    /// Reported from here because this hover handler is the one that receives the events: a
    /// second `onContinuousHover` on an ancestor never fired (verified live).
    var onPointerMoved: ((CGPoint) -> Void)?
    @State private var pendingToggle: DispatchWorkItem?
    @State private var pendingPoint: CGPoint?
    /// Side zone under the pointer, if any: its arrow is shown only then — a permanent pair of
    /// arrows on the page edges is a touch-screen cue, the pointer gives a better one.
    @State private var hoveredSide: Zone?

    private enum Zone { case previous, next, toggleControls, exit, openSettings, toggleDoublePage }

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            content
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(Rectangle())
                .simultaneousGesture(
                    SpatialTapGesture().onEnded { value in
                        handleClick(at: value.location, in: proxy.size)
                    }
                )
                .overlay(accessibilityZones(size: proxy.size).allowsHitTesting(false))
                .overlay(hoverHint(size: proxy.size).allowsHitTesting(false))
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        onPointerMoved?(location)
                        let zone = zonesEnabled && !isZoomed ? zone(at: location, in: proxy.size) : .toggleControls
                        let side: Zone? = (zone == .previous || zone == .next) ? zone : nil
                        if side != hoveredSide { hoveredSide = side }
                    case .ended:
                        if hoveredSide != nil { hoveredSide = nil }
                    }
                }
        }
    }

    @ViewBuilder
    private func hoverHint(size: CGSize) -> some View {
        HStack {
            Image(systemName: sharedActionMovesLeft == false ? "arrowtriangle.right" : "arrowtriangle.left")
                .opacity(hoveredSide == .previous ? 1 : 0)
            Spacer()
            Image(systemName: sharedActionMovesLeft == true ? "arrowtriangle.left" : "arrowtriangle.right")
                .opacity(hoveredSide == .next ? 1 : 0)
        }
        .font(.title2)
        .foregroundColor(hintColor.opacity(0.45))
        .padding(.horizontal, 14)
        .animation(.easeInOut(duration: 0.15), value: hoveredSide)
    }

    private static func sideWidth(for totalWidth: CGFloat) -> CGFloat {
        min(totalWidth * 0.18, 90)
    }

    private func zone(at point: CGPoint, in size: CGSize) -> Zone {
        guard zonesEnabled else { return .toggleControls }
        let corner = Self.cornerSize
        if hotCorners {
            if point.x <= corner, point.y <= corner { return .exit }
            if point.x >= size.width - corner, point.y <= corner { return .openSettings }
            if point.x >= size.width - corner, point.y >= size.height - corner { return .toggleDoublePage }
        }
        let side = Self.sideWidth(for: size.width)
        if point.x <= side { return .previous }
        if point.x >= size.width - side { return .next }
        return .toggleControls
    }

    private func handleClick(at point: CGPoint, in size: CGSize) {
        let zone = zone(at: point, in: size)
        switch zone {
        case .previous, .next:
            flushPendingToggle()
            guard !isZoomed else { return }
            if zone == .previous { onPrevious() } else { onNext() }
        case .exit:
            flushPendingToggle()
            onExit()
        case .openSettings:
            flushPendingToggle()
            onOpenSettings()
        case .toggleDoublePage:
            flushPendingToggle()
            onToggleDoublePage()
        case .toggleControls:
            if let pendingPoint, hypot(point.x - pendingPoint.x, point.y - pendingPoint.y) <= 40 {
                // Second click of a double-click: it zooms (handled by the page), it doesn't
                // toggle the controls twice.
                pendingToggle?.cancel()
                pendingToggle = nil
                self.pendingPoint = nil
                return
            }
            flushPendingToggle()
            let work = DispatchWorkItem {
                pendingToggle = nil
                pendingPoint = nil
                onToggleControls()
            }
            pendingToggle = work
            pendingPoint = point
            DispatchQueue.main.asyncAfter(deadline: .now() + min(NSEvent.doubleClickInterval, 0.3), execute: work)
        }
    }

    /// A pending toggle that is followed by an unrelated click was a genuine single click:
    /// run it now instead of dropping it.
    private func flushPendingToggle() {
        guard let work = pendingToggle else { return }
        pendingToggle = nil
        pendingPoint = nil
        work.cancel()
        onToggleControls()
    }

    /// VoiceOver equivalents of the zones (the gesture itself has no accessibility surface).
    @ViewBuilder
    private func accessibilityZones(size: CGSize) -> some View {
        if zonesEnabled {
            let side = Self.sideWidth(for: size.width)
            HStack(spacing: 0) {
                accessibilityZone(label: rightToLeft ? "Pagina successiva" : "Pagina precedente", action: onPrevious)
                    .frame(width: side)
                accessibilityZone(label: "Mostra o nascondi i controlli", action: onToggleControls)
                accessibilityZone(label: rightToLeft ? "Pagina precedente" : "Pagina successiva", action: onNext)
                    .frame(width: side)
            }
        }
    }

    private func accessibilityZone(label: String, action: @escaping () -> Void) -> some View {
        Color.clear
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text(LocalizedStringKey(label)))
            .accessibilityAction(.default, action)
    }
}

/// On the Mac there's no finger swipe: the equivalent is horizontal two-finger scrolling on
/// the trackpad (or the mouse's horizontal wheel), which SwiftUI doesn't expose — Mac's
/// DragGesture follows a drag with the button held down, not two fingers. We therefore read
/// it from scrollWheel events, with a threshold and a single trigger per gesture so as not
/// to skip several pages at once.
/// macOS: page-turning keys for the reader window, handled by a window-scoped local event
/// monitor. The bare-key equivalents in the "Vai" menu (←, →, Space) proved unreliable from a
/// real key press — AppKit only matches unmodified menu key equivalents in some cases, and a
/// focused control can swallow the arrows first — while the menu items themselves worked.
/// A local monitor runs before both, so it decides deterministically. Text input (the find
/// field, the page-jump stepper's field) always wins: the event goes through untouched
/// whenever a text view is first responder, and `isEnabled` is false while a card/sheet
/// with its own keyboard handling is up.
struct ReaderKeyMonitor: NSViewRepresentable {
    enum Key {
        /// Spatial: the arrow's own direction (the pagination flips it for manga).
        case left, right
        /// Reading order (Space, Page Down / Shift-Space, Page Up), like the menu's Space item.
        case forward, backward
        /// Home / End: first and last spread. Same reason as the arrows: the "Vai" menu's bare
        /// Home/End key equivalents aren't reliable from a real key press.
        case first, last
        case escape
    }

    var isEnabled: Bool
    /// Returns true when the key was consumed.
    let onKey: (Key) -> Bool

    func makeNSView(context: Context) -> NSView {
        let view = MonitoringView()
        view.isEnabled = isEnabled
        view.onKey = onKey
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? MonitoringView else { return }
        view.isEnabled = isEnabled
        view.onKey = onKey
    }

    final class MonitoringView: NSView {
        var isEnabled = true
        var onKey: ((Key) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else {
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
            guard isEnabled, let window, event.window === window, window.isKeyWindow else { return false }
            // Typing in a text field (the field editor is an NSTextView): never steal keys.
            if window.firstResponder is NSText { return false }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let key: Key
            switch event.keyCode {
            case 123 where modifiers.isEmpty: key = .left
            case 124 where modifiers.isEmpty: key = .right
            case 49 where modifiers.isEmpty: key = .forward
            case 49 where modifiers == .shift: key = .backward
            case 121 where modifiers.isEmpty: key = .forward   // Page Down
            case 116 where modifiers.isEmpty: key = .backward  // Page Up
            case 115 where modifiers.isEmpty: key = .first     // Home
            case 119 where modifiers.isEmpty: key = .last      // End
            case 53 where modifiers.isEmpty: key = .escape
            default: return false
            }
            return onKey?(key) ?? false
        }
    }
}

struct ScrollSwipeMonitor: NSViewRepresentable {
    /// +1 = next page, -1 = previous (in reading order, like the swipe on iOS).
    let onSwipe: (Int) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = MonitoringView()
        view.onSwipe = onSwipe
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? MonitoringView)?.onSwipe = onSwipe
    }

    final class MonitoringView: NSView {
        var onSwipe: ((Int) -> Void)?
        private var monitor: Any?
        private var accumulated: CGFloat = 0
        private var didFireForCurrentGesture = false

        // Also called when the view *leaves* a window: without the two guards, a monitor
        // would accumulate on every reopening of the reader, and a single swipe would turn
        // just as many pages.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else {
                removeMonitor()
                return
            }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.handle(event)
                return event
            }
        }

        private func handle(_ event: NSEvent) {
            // The monitor is app-wide, not view-scoped: without this filter we'd also react
            // to scrolling over settings or another window.
            guard let window = window, event.window === window,
                  bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            // The inertia after releasing the fingers is the tail of the same gesture:
            // counting it would turn a second page on its own.
            guard event.momentumPhase == [] else { return }
            // The page follows the fingers' physical direction (fingers to the left = next
            // page, like the swipe on iOS) whatever the "natural scrolling" preference: with it
            // on (the default, what this was tuned for) the deltas already match; with it off
            // they arrive inverted and used to turn the page the wrong way.
            let deltaX = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX

            // A traditional mouse wheel (not a trackpad) never sends `.began`/`.ended`:
            // `event.phase` always stays empty, so the phase-based reset below never
            // triggers for it. It needs to be handled separately, BEFORE the horizontal
            // dominance filter below — which includes it anyway, being just an additional
            // check.
            if event.phase.isEmpty {
                guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return }
                accumulated += deltaX
                guard abs(accumulated) > 40 else { return }
                let direction = accumulated < 0 ? 1 : -1
                accumulated = 0
                onSwipe?(direction)
                return
            }

            // The reset at the gesture's edges stays unconditional with respect to
            // horizontal dominance: a vertical gesture start/end frame must still zero out
            // the state, otherwise a subsequent gesture might come across as already
            // "consumed" and not turn the page.
            if event.phase.contains(.began) {
                accumulated = 0
                didFireForCurrentGesture = false
            }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                accumulated = 0
                didFireForCurrentGesture = false
                return
            }
            guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return }
            accumulated += deltaX
            guard !didFireForCurrentGesture, abs(accumulated) > 40 else { return }
            didFireForCurrentGesture = true
            onSwipe?(accumulated < 0 ? 1 : -1)
        }

        private func removeMonitor() {
            if let monitor = monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            removeMonitor()
        }
    }
}

/// Scroll events over a zoomed page, forwarded as a pan (see `PageView.zoomedScrollPanMonitor`).
/// Same app-wide local monitor as `ScrollSwipeMonitor`, filtered to this view's window and
/// bounds, and never consuming the event.
struct ScrollPanMonitor: NSViewRepresentable {
    let onPan: (CGFloat, CGFloat) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = MonitoringView()
        view.onPan = onPan
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? MonitoringView)?.onPan = onPan
    }

    final class MonitoringView: NSView {
        var onPan: ((CGFloat, CGFloat) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else {
                removeMonitor()
                return
            }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.handle(event)
                return event
            }
        }

        private func handle(_ event: NSEvent) {
            guard let window = window, event.window === window,
                  bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            // A classic mouse wheel reports lines, not points.
            let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
            onPan?(event.scrollingDeltaX * factor, event.scrollingDeltaY * factor)
        }

        private func removeMonitor() {
            if let monitor = monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            removeMonitor()
        }
    }
}

#endif

/// Measured width of the header's leading button group (see `ReaderView.header`): the
/// leading and trailing groups don't have the same number of icons (more on iPad/landscape,
/// where they're not collapsed into a menu), so an ordinary `HStack` with a `Spacer` on
/// each side of the title leaves it visibly off-center — verified live, exactly the "is the
/// title centered?" report. Reserving the wider group's width on both sides (see `header`)
/// keeps the title centered on the bar as a whole instead of centered between whatever
/// the two groups happen to measure. Not gated to iOS: `header` is shared with macOS.
struct HeaderLeadingWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// See `HeaderLeadingWidthKey`: separate key for the same reason `ChromeFooterHeightKey` is
/// separate from `ChromeHeightKey`.
struct HeaderTrailingWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Bottom edge (global coordinates) of the remote-page banner, so the page gestures can exclude it.
struct RemoteBannerBottomKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

#if os(iOS) || os(macOS)
/// Measured height of the top control bar (see `ReaderView.headerHeight`).
struct ChromeHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Like `ChromeHeightKey`, for the bottom bar: two distinct keys because the two
/// measurements travel through the same tree and a single one would merge them together.
struct ChromeFooterHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
#endif
