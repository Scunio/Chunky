import Foundation

/// What a tap on the left or right edge of the page does.
///
/// Stored as two flags for compatibility: `tapToPanEnabled` ("both edges do the same thing",
/// the old "Avanza al tocco sui bordi") and `tapEdgesGoBack` (that shared action goes back
/// instead of forward — what the arrow under the page number used to flip).
///
/// "Forward" and "back" are in *reading order*: in a manga, forward is towards the left.
/// Before this type existed both edges always moved right, so a manga reader with the option
/// on went backwards on every tap.
enum EdgeTapBehavior: String, CaseIterable, Identifiable {
    /// Left edge and right edge each turn towards their own side.
    case standard
    /// Both edges go to the next page.
    case bothForward
    /// Both edges go to the previous page.
    case bothBackward

    static let sharedActionKey = "tapToPanEnabled"
    static let goesBackKey = "tapEdgesGoBack"

    var id: String { rawValue }

    init(sharedAction: Bool, goesBack: Bool) {
        self = sharedAction ? (goesBack ? .bothBackward : .bothForward) : .standard
    }

    var sharedAction: Bool { self != .standard }
    var goesBack: Bool { self == .bothBackward }

    var label: String {
        switch self {
        case .standard: AppLocalization.localizedString("Sinistra indietro, destra avanti", comment: "Edge tap behavior")
        case .bothForward: AppLocalization.localizedString("Entrambi avanti", comment: "Edge tap behavior")
        case .bothBackward: AppLocalization.localizedString("Entrambi indietro", comment: "Edge tap behavior")
        }
    }

    /// When both edges share one action: whether it's the *leftward* turn (the zones'
    /// `onPrevious`, `advancePage(-1)`). `nil` in `.standard`, where each edge keeps its side.
    /// Forward in a manga is leftward, so forward/back and left/right only line up in
    /// left-to-right reading.
    func sharedActionMovesLeft(rightToLeft: Bool) -> Bool? {
        guard sharedAction else { return nil }
        return goesBack != rightToLeft
    }
}
