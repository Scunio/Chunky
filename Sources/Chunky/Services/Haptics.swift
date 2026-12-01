#if os(iOS)
import UIKit
#endif

/// Light taps for the moments that change something: a bookmark, a favorite, a comic marked
/// read, the end of a comic. iPhone only (the iPad has no Taptic Engine; elsewhere a no-op).
@MainActor
enum Haptics {
    static func tap() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    static func success() {
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }
}
