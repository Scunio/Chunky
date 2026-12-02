import SwiftUI

/// The layout choices as the reader sees them: this comic's own choice if it has one,
/// otherwise the default in Settings. Setting one from the reader saves it for this comic only.
extension ReaderContentView {
    private var override: ComicReaderOverride { readerOverrides.override(for: comic.id) }

    private var layoutChoice: PageLayoutChoice {
        if let raw = override.layout, let choice = PageLayoutChoice(rawValue: raw) { return choice }
        if defaultDoublePageAutoMode { return .automatic }
        return defaultDoublePageEnabled ? .double : .single
    }

    /// In automatic mode, double page simply follows the available space (isDoublePageAllowed).
    var isDoublePageAutoMode: Bool {
        get { layoutChoice == .automatic }
        nonmutating set {
            let choice: PageLayoutChoice = newValue ? .automatic : (layoutChoice == .double ? .double : .single)
            readerOverrides.update(comic.id) { $0.layout = choice.rawValue }
        }
    }

    /// Explicit single/double page choice, only valid when not in automatic mode.
    var isDoublePageEnabled: Bool {
        get { layoutChoice == .double }
        nonmutating set {
            readerOverrides.update(comic.id) { $0.layout = (newValue ? PageLayoutChoice.double : .single).rawValue }
        }
    }

    /// If true, the first page (usually the cover) is always shown alone even in double
    /// page, and pairing into two pages resumes from the second one.
    var isCoverAlone: Bool {
        override.coverAlone ?? defaultCoverAlone
    }

    /// The layout as one choice, for pickers (menu bar, Mac "Aspetto" popover): saved for this comic only.
    var pageLayoutChoice: Binding<PageLayoutChoice> {
        Binding(
            get: { layoutChoice },
            set: { choice in readerOverrides.update(comic.id) { $0.layout = choice.rawValue } }
        )
    }

    /// This comic's own cover choice; nil follows Settings.
    var coverAloneChoice: Binding<Bool?> {
        Binding(
            get: { override.coverAlone },
            set: { value in readerOverrides.update(comic.id) { $0.coverAlone = value } }
        )
    }

    #if os(iOS)
    var isVerticalScrollEnabled: Bool {
        get { override.vertical ?? defaultVerticalScrollEnabled }
        nonmutating set { readerOverrides.update(comic.id) { $0.vertical = newValue } }
    }
    #endif
}
