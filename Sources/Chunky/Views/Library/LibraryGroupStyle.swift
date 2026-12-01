import SwiftUI

/// How a group (a series, or a server folder) is presented in the grouped library.
/// iPhone, iPad and Mac; tvOS keeps its own layout.
enum LibraryGroupStyle: String, CaseIterable, Identifiable {
    /// A header, and the comics in a grid under it (always the case in A–Z view).
    case grid
    /// A stack of covers with the title and count; a tap opens the group into its grid.
    case stack

    static let storageKey = "libraryGroupStyle"

    var id: Self { self }

    var label: LocalizedStringKey {
        switch self {
        case .grid: "Griglia"
        case .stack: "Pila di copertine"
        }
    }

    var systemImage: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .stack: "square.stack"
        }
    }
}
