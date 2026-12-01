import CoreData
import SwiftUI

/// After the default reading direction changes in Settings: the new default only covers comics
/// added from now on, so ask whether the comics already in the library should switch too.
/// Without this, choosing "Manga" seemed to do nothing to a library that was already there.
struct ReadingDirectionApplyPrompt: ViewModifier {
    /// The direction just chosen, while the question is on screen.
    @Binding var pending: ReadingDirection?
    @Environment(\.managedObjectContext) private var context

    func body(content: Content) -> some View {
        content.alert(
            "Applicare a tutti i fumetti?",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { direction in
            Button("Applica a tutti") {
                direction.applyToAllComics(in: context)
                pending = nil
            }
            Button("Solo ai nuovi", role: .cancel) { pending = nil }
        } message: { _ in
            Text("La nuova direzione vale per i fumetti che aggiungerai. Puoi usarla anche per quelli già in libreria.")
        }
    }
}

extension ReadingDirection {
    /// Binding for the "Direzione predefinita" picker: stores the choice and, when some comics
    /// in the library read the other way, raises the question above.
    static func defaultBinding(
        rawValue: Binding<String>,
        pending: Binding<ReadingDirection?>,
        context: NSManagedObjectContext
    ) -> Binding<ReadingDirection> {
        Binding(
            get: { ReadingDirection(rawValue: rawValue.wrappedValue) ?? .leftToRight },
            set: { newValue in
                guard newValue.rawValue != rawValue.wrappedValue else { return }
                rawValue.wrappedValue = newValue.rawValue
                if !newValue.comicsReadingOtherwise(in: context).isEmpty { pending.wrappedValue = newValue }
            }
        )
    }
}
