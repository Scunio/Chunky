import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// Komga: lettura delle risposte JSON del server, id del libro, avanzamento inviato.
struct KomgaClientTests {
    @Test func decodesASeriesPage() throws {
        let json = Data("""
        {"content":[{"id":"S1","name":"dylan-dog","metadata":{"title":"Dylan Dog"},"booksCount":2},
                    {"id":"S2","name":"Tex","metadata":{"title":" "}}],
         "last":true,"number":0}
        """.utf8)
        let page = try JSONDecoder().decode(KomgaClient.Page<KomgaClient.Series>.self, from: json)
        #expect(page.content.map(\.displayTitle) == ["Dylan Dog", "Tex"])
        #expect(page.last == true)
    }

    @Test func bookFileNameKeepsTheServerFileOrUsesTheMediaType() throws {
        let json = Data("""
        {"content":[
          {"id":"B1","name":"Dylan Dog 001","url":"/comics/Dylan Dog/Dylan Dog 001.cbr","media":{"mediaType":"application/x-rar-compressed"}},
          {"id":"B2","name":"Tex 700","url":"/comics/Tex/Tex 700","media":{"mediaType":"application/pdf"}},
          {"id":"B3","name":"Senza url","media":{"mediaType":"application/zip"}}
        ],"last":true}
        """.utf8)
        let books = try JSONDecoder().decode(KomgaClient.Page<KomgaClient.Book>.self, from: json).content
        #expect(books.map(\.fileName) == ["Dylan Dog 001.cbr", "Tex 700.pdf", "Senza url.cbz"])
    }

    @Test func bookIDFromTheStoredFileURL() {
        #expect(KomgaClient.bookID(fromFileURL: "http://nas:25600/api/v1/books/0ABC123/file") == "0ABC123")
        #expect(KomgaClient.bookID(fromFileURL: "http://nas/opds/books/x.cbz") == nil)
        #expect(KomgaClient.bookID(fromFileURL: "smb://nas/share/file") == nil)
    }

    @Test func progressIsOneBasedAndCompletesOnTheLastPage() throws {
        let middle = try #require(KomgaClient.progressBody(page: 4, pageCount: 20))
        let middleJSON = try #require(try JSONSerialization.jsonObject(with: middle) as? [String: Any])
        #expect(middleJSON["page"] as? Int == 5)
        #expect(middleJSON["completed"] as? Bool == false)
        let last = try #require(KomgaClient.progressBody(page: 19, pageCount: 20))
        let lastJSON = try #require(try JSONSerialization.jsonObject(with: last) as? [String: Any])
        #expect(lastJSON["completed"] as? Bool == true)
        #expect(lastJSON["page"] == nil)
    }

    @Test func baseURLDropsAPIPathAndSlashes() {
        #expect(KomgaClient.baseURL(from: "http://nas:25600/")?.absoluteString == "http://nas:25600")
        #expect(KomgaClient.baseURL(from: "https://komga.example.com/api/v1/series")?.absoluteString == "https://komga.example.com")
        #expect(KomgaClient.baseURL(from: "https://example.com/komga//")?.absoluteString == "https://example.com/komga")
    }

    @Test func seriesListingAsksForBigPagesInIssueOrder() throws {
        let base = try #require(URL(string: "http://nas:25600/api/v1/series/S1/books"))
        let url = KomgaClient.listing(base, sort: "metadata.numberSort,asc")
        #expect(url.path.hasSuffix("/books"))
        #expect(url.query?.contains("size=500") == true)
        #expect(url.query?.contains("sort=metadata.numberSort,asc") == true)
    }
}
