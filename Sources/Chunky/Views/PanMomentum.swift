#if os(iOS)
import UIKit

/// The coasting after a drag, for the reader's hand-driven pan of a zoomed page.
///
/// The zoom views move `contentOffset` by hand from a window-level recognizer (see
/// `ZoomableImageView`), so the scroll view's own deceleration never runs: without this the
/// page stopped dead the moment the finger lifted, unlike Photos or Safari.
///
/// It decelerates the way a scroll view does (`UIScrollView.DecelerationRate.normal`), stops at
/// the edges of the zoomed page, and gives way to anything that touches the page again.
final class PanMomentum {
    /// Points per second below which the page counts as stopped.
    static let stopSpeed: CGFloat = 20

    private weak var scrollView: UIScrollView?
    private var velocity = CGPoint.zero
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0

    var isRunning: Bool { link != nil }

    deinit { link?.invalidate() }

    /// Starts coasting from `velocity`, in content-offset points per second (the opposite of
    /// the finger's). Too slow to notice: nothing starts.
    func start(on scrollView: UIScrollView, velocity: CGPoint) {
        stop()
        guard hypot(velocity.x, velocity.y) > Self.stopSpeed * 4 else { return }
        self.scrollView = scrollView
        self.velocity = velocity
        let link = CADisplayLink(target: LinkTarget(self), selector: #selector(LinkTarget.tick(_:)))
        lastTimestamp = 0
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        velocity = .zero
    }

    fileprivate func tick(_ link: CADisplayLink) {
        guard let scrollView, scrollView.zoomScale > 1.01 else { return stop() }
        let dt = lastTimestamp == 0 ? link.duration : link.timestamp - lastTimestamp
        lastTimestamp = link.timestamp
        let next = Self.advance(
            offset: scrollView.contentOffset,
            velocity: velocity,
            dt: dt,
            clamp: scrollView.clampedContentOffset
        )
        scrollView.contentOffset = next.offset
        velocity = next.velocity
        if hypot(velocity.x, velocity.y) < Self.stopSpeed { stop() }
    }

    /// One step of the deceleration. The pure part, so it can be tested without a display link.
    static func advance(
        offset: CGPoint, velocity: CGPoint, dt: TimeInterval, clamp: (CGPoint) -> CGPoint
    ) -> (offset: CGPoint, velocity: CGPoint) {
        // The scroll view's rate is a factor per millisecond.
        let decay = CGFloat(pow(Double(UIScrollView.DecelerationRate.normal.rawValue), dt * 1000))
        let travelled = CGPoint(x: velocity.x * CGFloat(dt) * (1 + decay) / 2, y: velocity.y * CGFloat(dt) * (1 + decay) / 2)
        let wanted = CGPoint(x: offset.x + travelled.x, y: offset.y + travelled.y)
        let clamped = clamp(wanted)
        var next = CGPoint(x: velocity.x * decay, y: velocity.y * decay)
        // An edge takes the speed along that axis, and only that axis.
        if clamped.x != wanted.x { next.x = 0 }
        if clamped.y != wanted.y { next.y = 0 }
        return (clamped, next)
    }
}

/// The display link retains its target: this keeps that from being the momentum itself.
private final class LinkTarget: NSObject {
    private weak var momentum: PanMomentum?

    init(_ momentum: PanMomentum) { self.momentum = momentum }

    @objc func tick(_ link: CADisplayLink) {
        guard let momentum else { return link.invalidate() }
        momentum.tick(link)
    }
}
#endif
