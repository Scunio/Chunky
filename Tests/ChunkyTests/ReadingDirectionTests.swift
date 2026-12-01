import CoreData
import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// Cambiare la direzione predefinita vale per i fumetti nuovi; "Applica a tutti" deve girare
/// tutta la libreria, compresi i fumetti senza direzione salvata e quelli dei NAS.
struct ReadingDirectionTests {
    @Test func applyToAllTurnsEveryComicToManga() throws {
        let context = try TestStore.makeContext()
        let western = ComicEntity.create(title: "A", relativePath: "A.cbz", format: .cbz, in: context)
        let legacy = ComicEntity.create(title: "B", relativePath: "B.cbz", format: .cbz, in: context)
        legacy.readingDirectionRawValue = nil
        let remote = ComicEntity.create(
            title: "C", relativePath: "C.cbz", format: .cbz,
            isRemotePlaceholder: true, sourceAccountID: UUID(), sourceRelativePath: "smb://nas/C.cbz", in: context
        )
        let manga = ComicEntity.create(title: "D", relativePath: "D.cbz", format: .cbz, readingDirection: .rightToLeft, in: context)

        #expect(ReadingDirection.rightToLeft.comicsReadingOtherwise(in: context).count == 3)
        let changed = ReadingDirection.rightToLeft.applyToAllComics(in: context)

        #expect(changed == 3)
        for comic in [western, legacy, remote, manga] {
            #expect(comic.readingDirection == .rightToLeft)
        }
        #expect(ReadingDirection.rightToLeft.comicsReadingOtherwise(in: context).isEmpty)
    }

    @Test func comicsWithoutAStoredDirectionAlreadyReadWestern() throws {
        let context = try TestStore.makeContext()
        let legacy = ComicEntity.create(title: "A", relativePath: "A.cbz", format: .cbz, in: context)
        legacy.readingDirectionRawValue = nil
        #expect(ReadingDirection.leftToRight.comicsReadingOtherwise(in: context).isEmpty)
    }

    @Test func userDefaultFollowsSettings() throws {
        let name = "ReadingDirectionTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        #expect(ReadingDirection.userDefault(defaults) == .leftToRight)
        defaults.set(ReadingDirection.rightToLeft.rawValue, forKey: "defaultReadingDirection")
        #expect(ReadingDirection.userDefault(defaults) == .rightToLeft)
    }
}
