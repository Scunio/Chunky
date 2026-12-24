import SwiftUI

/// The card at the top of the library (iPhone and iPad): what it shows. Chosen with a long
/// press on the card, or in Settings › Libreria.
enum LibraryHeaderCardStyle: String, CaseIterable, Identifiable {
    /// The comic being read: small cover, progress, pages left (the original card).
    case classic
    /// The same comic, bigger.
    case featured
    /// A row with the comics in progress.
    case inProgress
    /// Days of reading in a row, and this week's pages.
    case streak
    /// One line: title, progress, play.
    case compact
    /// No card: the grid starts right at the top.
    case hidden

    static let storageKey = "libraryHeaderCardStyle"

    var id: Self { self }

    var label: LocalizedStringKey {
        switch self {
        case .classic: "Classica"
        case .featured: "In evidenza"
        case .inProgress: "In corso"
        case .streak: "Serie di giorni"
        case .compact: "Compatta"
        case .hidden: "Nessuna"
        }
    }

    var systemImage: String {
        switch self {
        case .classic: "rectangle.portrait.on.rectangle.portrait"
        case .featured: "rectangle.portrait"
        case .inProgress: "rectangle.stack"
        case .streak: "flame"
        case .compact: "minus.rectangle"
        case .hidden: "eye.slash"
        }
    }

    /// The card actually shown: the streak is statistics, so without Pro the classic card takes
    /// its place. The stored preference is kept.
    static func effective(rawValue: String, isPro: Bool) -> Self {
        let style = Self(rawValue: rawValue) ?? .classic
        return style == .streak && !StatisticsGate.isShown(isPro: isPro, on: .iOS) ? .classic : style
    }

    /// The name in the pickers, marking the style that needs Pro.
    func pickerTitle(isPro: Bool) -> Text {
        self == Self.effective(rawValue: rawValue, isPro: isPro) ? Text(label) : Text(label) + Text(verbatim: " · Pro")
    }

    /// Whether the card shows something with no comic in progress (the streak does).
    var worksWithoutComicInProgress: Bool { self == .streak }
}
