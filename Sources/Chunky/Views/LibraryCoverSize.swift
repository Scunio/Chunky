import SwiftUI

/// How big the covers are in the library grid (⋯ › Copertine, or a pinch on iPhone and iPad).
/// "Muro" packs them edge to edge without titles, for browsing by cover alone.
enum LibraryCoverSize: String, CaseIterable, Identifiable {
    case wall, small, medium, large

    static let storageKey = "libraryCoverSize"

    var id: Self { self }

    var label: LocalizedStringKey {
        switch self {
        case .wall: "Muro di copertine"
        case .small: "Piccole"
        case .medium: "Medie"
        case .large: "Grandi"
        }
    }

    var systemImage: String {
        switch self {
        case .wall: "square.grid.4x3.fill"
        case .small: "square.grid.3x3"
        case .medium: "square.grid.2x2"
        case .large: "rectangle.grid.1x2"
        }
    }

    var showsTitles: Bool { self != .wall }

    /// Grid columns on iPhone, iPad and Mac (tvOS keeps its fixed focus-friendly grid).
    /// `medium` is what the library always had.
    func columns(isCompactWidth: Bool) -> [GridItem] {
        switch (self, isCompactWidth) {
        case (.wall, true): [GridItem(.adaptive(minimum: 72, maximum: 90), spacing: 3)]
        case (.wall, false): [GridItem(.adaptive(minimum: 96, maximum: 120), spacing: 4)]
        case (.small, true): [GridItem(.adaptive(minimum: 80, maximum: 96), spacing: 10)]
        case (.small, false): [GridItem(.adaptive(minimum: 104, maximum: 130), spacing: 12)]
        case (.medium, true): [GridItem(.adaptive(minimum: 100, maximum: 120), spacing: 12)]
        case (.medium, false): [GridItem(.adaptive(minimum: 130, maximum: 180), spacing: 16)]
        case (.large, true): [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 16)]
        case (.large, false): [GridItem(.adaptive(minimum: 200, maximum: 260), spacing: 20)]
        }
    }

    /// Row spacing: tight for the wall, as before otherwise.
    var rowSpacing: CGFloat { self == .wall ? 3 : 20 }

    /// One step bigger or smaller, for the pinch.
    func stepped(bigger: Bool) -> LibraryCoverSize {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self) else { return self }
        let next = bigger ? all.index(after: index) : all.index(before: index)
        return all.indices.contains(next) ? all[next] : self
    }
}

private struct LibraryShowsTitlesKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// False in the cover wall: cells show the cover alone.
    var libraryShowsTitles: Bool {
        get { self[LibraryShowsTitlesKey.self] }
        set { self[LibraryShowsTitlesKey.self] = newValue }
    }
}

#if os(iOS)
/// Pinch out for bigger covers, in for smaller (like Photos). One step per gesture.
struct LibraryCoverPinch: ViewModifier {
    @Binding var size: LibraryCoverSize

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            MagnifyGesture(minimumScaleDelta: 0.1)
                .onEnded { value in
                    let scale = value.magnification
                    guard scale > 1.25 || scale < 0.8 else { return }
                    let next = size.stepped(bigger: scale > 1)
                    guard next != size else { return }
                    withAnimation(.snappy) { size = next }
                }
        )
        .sensoryFeedback(.selection, trigger: size)
    }
}
#endif
