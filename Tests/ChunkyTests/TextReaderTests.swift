import CoreData
import Foundation
import Testing

@MainActor
struct TextReaderTests {
    @Test func booksNeedProAndAreNotReadOnAppleTV() {
        for platform in [ProPlatform.iOS, .macOS] {
            #expect(TextBookAccess.resolve(platform: platform, isPro: true) == .allowed)
            #expect(TextBookAccess.resolve(platform: platform, isPro: false) == .needsPro)
        }
        #expect(TextBookAccess.resolve(platform: .tvOS, isPro: true) == .unsupported)
        #expect(ProFeature.available(on: .iOS).contains(.textEPUB))
    }

    @Test func aKnownBookIsNotDownloadedWhereItCannotBeRead() throws {
        let context = try TestStore.makeMainQueueContext()
        let source = "http://libri.test/\(UUID().uuidString)"
        let account = RemoteAccountEntity.create(
            kind: .kavita, name: "Libri", serverURLString: "http://libri.test",
            username: nil, password: nil, autoScanEnabled: false, in: context
        )
        let comic = ComicEntity.create(title: "Libro", relativePath: "\(UUID().uuidString).epub", format: .epub,
                                       isRemotePlaceholder: true, sourceAccountID: account.id,
                                       sourceRelativePath: source, in: context)
        TextBookSources.insert(source)
        ComicDownloadService.textBookAccess = { .needsPro }
        defer { ComicDownloadService.textBookAccess = { TextBookAccess.current } }

        var refusal: Error?
        let item = ComicDownloadService.downloadIfNeeded(comic: comic, completion: { refusal = $0 })

        #expect(item == nil)
        #expect(refusal as? ComicReadError == .textBookNeedsPro)
        #expect(comic.isRemotePlaceholder)
    }

    private final class Sent {
        var pushes: [Int32] = []
        var finished = 0
    }

    private func progress(_ book: ComicEntity, incognito: Bool, in context: NSManagedObjectContext,
                          sent: Sent = Sent()) -> TextReadingProgress {
        let outlets = TextReadingProgress.Outlets(push: { sent.pushes.append($0.lastReadPage) },
                                                  finished: { _ in sent.finished += 1 })
        return TextReadingProgress(comic: book, count: 40, policy: .init(isIncognito: incognito),
                                   context: context, outlets: outlets)
    }

    private func comic(in context: NSManagedObjectContext) -> ComicEntity {
        ComicEntity.create(title: "Libro", relativePath: "libro.epub", format: .epub, in: context)
    }

    @Test func progressFixesTheSizeAndRecordsPositions() throws {
        let context = try TestStore.makeMainQueueContext()
        let book = comic(in: context)
        // As a comic of illustrations would have left it: three "pages", the last one reached.
        book.pageCount = 3
        book.lastReadPage = 2
        let sent = Sent()
        let progress = progress(book, incognito: false, in: context, sent: sent)

        #expect(progress.open() == 2)
        #expect(book.pageCount == 40)
        #expect(!book.isFinished)

        progress.record(12)
        #expect(book.lastReadPage == 12)
        #expect(book.dateLastOpened != nil)
        progress.record(39)
        #expect(book.isFinished)
        #expect(sent.pushes == [12, 39])
        #expect(sent.finished == 1)
        #expect(progress.remoteChange(to: 39, showing: 39) == nil)
        progress.abandon()
    }

    @Test func incognitoLeavesTheProgressAlone() throws {
        let context = try TestStore.makeMainQueueContext()
        let book = comic(in: context)
        let sent = Sent()
        let progress = progress(book, incognito: true, in: context, sent: sent)
        #expect(progress.open() == 0)
        progress.record(39)
        #expect(sent.pushes.isEmpty)
        #expect(sent.finished == 0)
        #expect(book.lastReadPage == 0)
        #expect(book.dateLastOpened == nil)
        // Filling in the size is allowed.
        #expect(book.pageCount == 40)
    }

    @Test func aNewerPositionFromElsewhereIsOfferedAndAStaleOneUndone() throws {
        let context = try TestStore.makeMainQueueContext()
        let book = comic(in: context)
        let progress = progress(book, incognito: false, in: context)
        _ = progress.open()
        progress.record(10, at: Date(timeIntervalSince1970: 1000))

        book.lastReadPage = 20
        book.dateLastOpened = Date(timeIntervalSince1970: 2000)
        #expect(progress.remoteChange(to: 20, showing: 10) == 20)

        book.lastReadPage = 4
        book.dateLastOpened = Date(timeIntervalSince1970: 500)
        #expect(progress.remoteChange(to: 4, showing: 10) == nil)
        #expect(book.lastReadPage == 10)
        progress.abandon()
    }

    @Test func theLibraryAnalysisOfABookCountsPositions() throws {
        let url = try TextEPUBFixture.book([("c1", TextEPUBFixture.chapter(4500))])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(LibraryViewModel.analyzeComic(at: url, format: .epub)?.pageCount == 5)
    }

    @Test func theStylePagesTheChapterInColumns() {
        let css = TextReaderStyle(fontSize: 99, theme: .sepia, margins: .wide)
            .css(width: 390, height: 700, systemIsDark: true)
        #expect(css.contains("column-width: 294px"))
        #expect(css.contains("font-size: 36px"))
        #expect(css.contains("#F4ECD8"))
        #expect(TextReaderStyle(theme: .automatic).colors(systemIsDark: true).background == 0x121212)
    }

    #if !os(tvOS)
    @Test func onlyADarkPageRecoloursTheBooksRules() {
        func css(_ theme: TextReaderStyle.Theme, systemIsDark: Bool) -> String {
            TextReaderStyle(theme: theme).css(width: 390, height: 700, systemIsDark: systemIsDark)
        }
        #expect(css(.dark, systemIsDark: false).contains("border-color: #D6D6D6"))
        #expect(css(.automatic, systemIsDark: true).contains("border-color"))
        for theme in [TextReaderStyle.Theme.light, .sepia, .automatic] {
            #expect(!css(theme, systemIsDark: false).contains("border-color"))
        }
    }

    @Test func schemeAddressesAndViewport() throws {
        let url = try #require(EPUBSchemeHandler.url(forPath: "OEBPS/capitolo uno.xhtml"))
        #expect(url.absoluteString == "chunkybook://book/OEBPS/capitolo%20uno.xhtml")
        #expect(EPUBSchemeHandler.path(of: url) == "OEBPS/capitolo uno.xhtml")
        #expect(EPUBSchemeHandler.path(of: try #require(URL(string: "https://example.com/a"))) == nil)
        let html = Data(#"<html><head><meta name="viewport" content="width=1200"/></head></html>"#.utf8)
        let result = String(decoding: EPUBSchemeHandler.addingViewport(to: html), as: UTF8.self)
        #expect(!result.contains("1200"))
        #expect(result.contains("width=device-width"))
    }
    #endif
}
