#if os(iOS)
import UIKit
import Testing

@Suite("Tasti del lettore")
struct ReaderKeyCommandsTests {
    @Test("Frecce, Spazio e Pagina su/giù hanno il verso giusto")
    func mapsEveryKey() {
        #expect(ReaderKeyCommands.key(for: UIKeyCommand.inputLeftArrow) == .left)
        #expect(ReaderKeyCommands.key(for: UIKeyCommand.inputRightArrow) == .right)
        #expect(ReaderKeyCommands.key(for: UIKeyCommand.inputPageUp) == .backward)
        #expect(ReaderKeyCommands.key(for: UIKeyCommand.inputPageDown) == .forward)
        #expect(ReaderKeyCommands.key(for: " ") == .forward)
    }

    @Test("Tutti i tasti hanno la precedenza sul sistema, e nessuno quando il lettore è coperto")
    @MainActor
    func registersKeysWithPriority() throws {
        let view = ReaderKeyCommands.KeyView()
        let commands = try #require(view.keyCommands)
        #expect(commands.compactMap(\.input) == ReaderKeyCommands.inputs)
        let allHavePriority = commands.allSatisfy { $0.wantsPriorityOverSystemBehavior }
        #expect(allHavePriority)
        view.isActive = false
        #expect(view.keyCommands?.isEmpty == true)
    }
}
#endif
