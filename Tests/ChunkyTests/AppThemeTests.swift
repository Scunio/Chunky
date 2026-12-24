import Combine
import Foundation
import Testing

/// Il tema si annuncia solo quando cambia un colore: con `@AppStorage` e le chiavi col punto lo
/// faceva a ogni scrittura in `UserDefaults`, la libreria si ridisegnava di continuo e il menu
/// "+" tornava in cima mentre lo si scorreva.
@MainActor
struct AppThemeTests {
    @Test func unrelatedDefaultsWritesDoNotPublish() async throws {
        let theme = AppTheme()
        var changes = 0
        let observation = theme.objectWillChange.sink { changes += 1 }
        defer {
            observation.cancel()
            UserDefaults.standard.removeObject(forKey: "appThemeTests.unrelated")
        }

        for value in 1...3 {
            UserDefaults.standard.set(value, forKey: "appThemeTests.unrelated")
            try await Task.sleep(for: .milliseconds(100))
        }

        #expect(changes == 0)
    }
}
