import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// "Avanti" e "indietro" sui bordi seguono l'ordine di lettura: in un manga avanti è verso
/// sinistra. Prima entrambi i bordi andavano sempre a destra, cioè indietro nei manga.
struct EdgeTapBehaviorTests {
    @Test func standardKeepsEachEdgeOnItsSide() {
        #expect(EdgeTapBehavior.standard.sharedActionMovesLeft(rightToLeft: false) == nil)
        #expect(EdgeTapBehavior.standard.sharedActionMovesLeft(rightToLeft: true) == nil)
    }

    @Test func forwardMovesRightInWesternAndLeftInManga() {
        #expect(EdgeTapBehavior.bothForward.sharedActionMovesLeft(rightToLeft: false) == false)
        #expect(EdgeTapBehavior.bothForward.sharedActionMovesLeft(rightToLeft: true) == true)
    }

    @Test func backwardMovesLeftInWesternAndRightInManga() {
        #expect(EdgeTapBehavior.bothBackward.sharedActionMovesLeft(rightToLeft: false) == true)
        #expect(EdgeTapBehavior.bothBackward.sharedActionMovesLeft(rightToLeft: true) == false)
    }

    @Test func storedFlagsRoundTrip() {
        for behavior in EdgeTapBehavior.allCases {
            let restored = EdgeTapBehavior(sharedAction: behavior.sharedAction, goesBack: behavior.goesBack)
            #expect(restored == behavior)
        }
        // "Indietro" left over with the shared action off is just the standard layout.
        #expect(EdgeTapBehavior(sharedAction: false, goesBack: true) == .standard)
    }
}
