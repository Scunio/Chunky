import SwiftUI
#if os(iOS)
import UIKit
#endif

/// "Mantieni lo zoom": the zoom chosen on one page carries over to the next ones until the
/// comic is closed, starting from where reading starts (top left, top right in a manga) —
/// the way you read a page panel by panel on a phone.
///
/// One instance per open comic (`ReaderContentView` is rebuilt for every comic), shared by
/// every page view through the environment. A plain reference on purpose: the pages only
/// read it when they become the visible one, nothing needs to redraw when it changes.
final class ZoomLock {
    static let enabledKey = "zoomLockEnabled"

    var isEnabled = false
    /// The last scale the reader chose by hand on the visible page; 1 = no zoom to keep.
    var scale: CGFloat = 1

    /// The scale a page that just became visible should take, if any.
    var scaleToApply: CGFloat? {
        isEnabled && scale > 1.01 ? scale : nil
    }

    /// Records a scale the reader set by hand (pinch, double tap). Zooming back out to 1
    /// releases the lock until the next zoom.
    func record(_ newScale: CGFloat) {
        guard isEnabled else { return }
        scale = newScale
    }
}

private struct ZoomLockKey: EnvironmentKey {
    static let defaultValue: ZoomLock? = nil
}

extension EnvironmentValues {
    var zoomLock: ZoomLock? {
        get { self[ZoomLockKey.self] }
        set { self[ZoomLockKey.self] = newValue }
    }
}

#if os(iOS)
extension UIScrollView {
    /// Zooms to `scale` and shows the corner where reading starts: top left, or top right
    /// for right-to-left reading.
    func applyLockedZoom(_ scale: CGFloat, rightToLeft: Bool) {
        setZoomScale(min(max(scale, minimumZoomScale), maximumZoomScale), animated: false)
        let minX = -contentInset.left
        let maxX = max(contentSize.width - bounds.width + contentInset.right, minX)
        contentOffset = CGPoint(x: rightToLeft ? maxX : minX, y: -contentInset.top)
    }
}
#endif
