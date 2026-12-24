#if !os(tvOS)
import Foundation
import Network
import Testing
import WebKit

/// The real web view, off screen: paging, resuming, and what a book is not allowed to do.
@MainActor
struct TextPageControllerTests {
    private final class Connections: @unchecked Sendable {
        private let lock = NSLock()
        private var hosts: [String] = []
        var isUntouched: Bool { lock.withLock { hosts.isEmpty } }
        func add() { lock.withLock { hosts.append("connessione") } }
    }

    /// `line` and `state` say which wait gave up, and on what: on CI that is all there is to see.
    private func waitUntil(line: Int = #line, state: () -> String = { "" }, _ condition: () -> Bool) async throws {
        // Generous: the first web view of a cold simulator on CI takes far longer than here.
        for _ in 0..<3600 where !condition() {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(condition(), "attesa alla riga \(line) \(state())")
    }

    private func chapter(_ name: String, paragraphs: Int, extra: String = "") -> (String, String) {
        let text = (0..<paragraphs).map { "<p>Paragrafo \($0) del capitolo \(name), con abbastanza parole per andare a capo più volte.</p>" }
        return (name, """
        <?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>\(name)</title></head>
        <body>\(extra)<h1 id="titolo">\(name)</h1>\(text.joined())</body></html>
        """)
    }

    @Test func pagesResumesAndKeepsTheBookShutIn() async throws {
        let connections = Connections()
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connections.add()
            connection.cancel()
        }
        listener.start(queue: .global())
        defer { listener.cancel() }
        try await waitUntil { (listener.port?.rawValue ?? 0) > 0 }
        let remote = "http://127.0.0.1:\(listener.port?.rawValue ?? 0)"

        let hostile = """
        <script>document.title = 'eseguito'</script><img src="\(remote)/x.png"/>
        <link rel="stylesheet" href="\(remote)/x.css"/><iframe src="\(remote)/frame"></iframe>
        """
        let url = try TextEPUBFixture.book([chapter("uno", paragraphs: 40, extra: hostile), chapter("due", paragraphs: 40)])
        defer { try? FileManager.default.removeItem(at: url) }
        let book = try #require(try TextEPUBBook.open(fileURL: url))

        let controller = TextPageController(book: book)
        var turns: [Int] = []
        controller.onTurn = { turns.append($0) }
        let size = CGSize(width: 320, height: 480)
        let state = { "capitolo \(controller.chapter) pagina \(controller.page)/\(controller.pages) "
            + "fase \(controller.stage) posizione \(controller.position) caricamento \(controller.isLoading) giri \(turns)" }
        controller.webView.frame = CGRect(origin: .zero, size: size)
        let css = TextReaderStyle().css(width: 320, height: 480, systemIsDark: false)
        controller.apply(size: size, css: css)
        let started = Date()
        controller.open(position: 0)
        try await waitUntil(state: state) { !controller.isLoading }
        print("EPUB: primo capitolo in \(Date().timeIntervalSince(started)) s")

        #expect(controller.pages > 3)
        #expect(controller.page == 0)
        #expect(turns.isEmpty)
        let title = try await controller.webView.evaluateJavaScript("document.title") as? String
        #expect(title == "uno")

        controller.next()
        try await waitUntil(state: state) { turns.count == 1 }
        #expect(controller.page == 1)

        // To the end of the book, chapter change included.
        var steps = 0
        while steps < 100 {
            try await waitUntil(state: state) { !controller.isLoading }
            let before = turns.count
            guard controller.next() else { break }
            try await waitUntil(state: state) { turns.count > before }
            steps += 1
        }
        #expect(controller.chapter == 1)
        #expect(controller.position == book.positions.count - 1)
        #expect(turns == turns.sorted())
        #expect(turns.dropLast().allSatisfy { $0 < book.positions.count - 1 })

        // A position in the second chapter opens there, and opening records nothing.
        let middle = book.positions.count * 3 / 4
        let recorded = turns.count
        controller.open(position: middle)
        try await waitUntil(state: state) { !controller.isLoading }
        #expect(controller.chapter == 1)
        #expect(controller.position == middle)
        #expect(controller.page > 0)
        #expect(turns.count == recorded)

        // A bigger font: same place, more pages.
        let pages = controller.pages
        controller.apply(size: size, css: TextReaderStyle(fontSize: 30).css(width: 320, height: 480, systemIsDark: false))
        try await waitUntil(state: state) { !controller.isLoading && controller.pages > pages }
        #expect(controller.position == middle)

        // Backwards into the first chapter lands on its last page.
        controller.open(position: 0)
        try await waitUntil(state: state) { !controller.isLoading }
        controller.next()
        try await waitUntil(state: state) { controller.page == 1 }
        controller.jump(to: TextEPUBBook.ContentsEntry(id: 0, title: "due", chapter: 1, fragment: "titolo", level: 0))
        try await waitUntil(state: state) { !controller.isLoading && controller.chapter == 1 }
        #expect(controller.page == 0)
        controller.previous()
        try await waitUntil(state: state) { !controller.isLoading && controller.chapter == 0 }
        #expect(controller.page == controller.pages - 1)

        #expect(connections.isUntouched)
    }
}
#endif
