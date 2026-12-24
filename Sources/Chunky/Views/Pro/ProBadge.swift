import SwiftUI

/// The mark of a Pro feature. Shown only while Pro is on sale (the caller decides).
struct ProBadge: View {
    var body: some View {
        Text(verbatim: "PRO")
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(.white)
            .background(Color.accentColor, in: Capsule())
    }
}
