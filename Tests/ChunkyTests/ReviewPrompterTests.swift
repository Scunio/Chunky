import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// La richiesta di valutazione deve arrivare solo nei momenti giusti: mai al primo fumetto
/// finito, al massimo una volta ogni 120 giorni e per versione, mai se disattivata.
struct ReviewPrompterTests {
    private func makePrompter(now: Date = Date(timeIntervalSince1970: 1_800_000_000), version: String = "1.0.14") throws -> ReviewPrompter {
        let name = "ReviewPrompterTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return ReviewPrompter(defaults: defaults, now: { now }, appVersion: version, isSuppressed: false)
    }

    @Test func neverAsksAfterTheFirstFinishedComic() throws {
        var prompter = try makePrompter()
        let asked1 = prompter.comicFinished()
        #expect(asked1 == false)
    }

    @Test func asksAfterTheSecondFinishedComic() throws {
        var prompter = try makePrompter()
        _ = prompter.comicFinished()
        let asked2 = prompter.comicFinished()
        #expect(asked2)
    }

    @Test func asksOnlyOncePerVersionAndInterval() throws {
        var prompter = try makePrompter()
        _ = prompter.comicFinished()
        let asked3 = prompter.comicFinished()
        #expect(asked3)
        let asked4 = prompter.comicFinished()
        #expect(asked4 == false)
    }

    @Test func asksAgainAfter120DaysWithANewVersion() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var prompter = try makePrompter(now: start)
        _ = prompter.comicFinished()
        let asked5 = prompter.comicFinished()
        #expect(asked5)

        prompter.now = { start.addingTimeInterval(119 * 24 * 60 * 60) }
        prompter.appVersion = "1.0.15"
        let asked6 = prompter.comicFinished()
        #expect(asked6 == false)

        prompter.now = { start.addingTimeInterval(121 * 24 * 60 * 60) }
        let asked7 = prompter.comicFinished()
        #expect(asked7)
    }

    @Test func doesNotAskAgainForTheSameVersionEvenAfter120Days() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var prompter = try makePrompter(now: start)
        _ = prompter.comicFinished()
        let asked8 = prompter.comicFinished()
        #expect(asked8)

        prompter.now = { start.addingTimeInterval(200 * 24 * 60 * 60) }
        let asked9 = prompter.comicFinished()
        #expect(asked9 == false)
    }

    @Test func neverAsksWhenTurnedOff() throws {
        var prompter = try makePrompter()
        prompter.defaults.set(false, forKey: ReviewPrompter.enabledKey)
        _ = prompter.comicFinished()
        let asked10 = prompter.comicFinished()
        #expect(asked10 == false)
    }

    @Test func neverAsksDuringUITests() throws {
        var prompter = try makePrompter()
        prompter.isSuppressed = true
        _ = prompter.comicFinished()
        let asked11 = prompter.comicFinished()
        #expect(asked11 == false)
    }
}
