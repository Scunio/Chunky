import Foundation
import Testing

struct IssueNumberTests {
    @Test(arguments: [
        ("Berserk v01", 1), ("Berserk Vol. 12", 12), ("Akira volume 3", 3), ("Monster tome 7 (Kana)", 7),
        ("Berserk_v02", 2)
    ])
    func volumes(title: String, number: Int) {
        let parsed = IssueNumber.parse(title)
        #expect(parsed.number(for: .volumes) == number)
        #expect(parsed.number(for: .chapters) == nil)
        #expect(parsed.suggestedUnit == .volumes)
    }

    @Test(arguments: [("One Piece c012", 12), ("One Piece ch. 1044", 1044), ("Bleach Chapter 5", 5), ("Naruto cap.3", 3)])
    func chapters(title: String, number: Int) {
        let parsed = IssueNumber.parse(title)
        #expect(parsed.number(for: .chapters) == number)
        #expect(parsed.number(for: .volumes) == nil)
    }

    @Test(arguments: [
        ("Saga #3", 3), ("Topolino 3594", 3594), ("Dylan Dog 012 - L'alba", 12), ("Vinland Saga 12.5", 12),
        ("Akira 3 (2019)", 3), ("Paper Girls 2 of 5", 2), ("Saga 007 [Digital] (of 12)", 7)
    ])
    func bareNumbersServeEitherUnit(title: String, number: Int) {
        let parsed = IssueNumber.parse(title)
        #expect(parsed.number(for: .chapters) == number)
        #expect(parsed.number(for: .volumes) == number)
    }

    @Test(arguments: ["Watchmen", "Sin City (1991)", "Annual 2019", "20th Century Boys", "Vol. 0", "Il ritorno di X-23"])
    func nothingToSend(title: String) {
        let parsed = IssueNumber.parse(title)
        #expect(parsed.number(for: .chapters) == nil)
        #expect(parsed.number(for: .volumes) == nil)
    }

    @Test func numbersInTheSeriesNameAreNotTheIssue() {
        #expect(IssueNumber.parse("100 Bullets", series: "100 Bullets").number(for: .chapters) == nil)
        #expect(IssueNumber.parse("100 Bullets 05", series: "100 Bullets").number(for: .chapters) == 5)
        #expect(IssueNumber.parse("Area 51", series: "Area 51").number(for: .volumes) == nil)
        #expect(IssueNumber.parse("Team 7 v2", series: "Team 7").number(for: .volumes) == 2)
    }

    @Test func volumeAndChapterTogether() {
        let parsed = IssueNumber.parse("Berserk v03 c021")
        #expect(parsed.number(for: .volumes) == 3)
        #expect(parsed.number(for: .chapters) == 21)
    }
}
