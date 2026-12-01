import CoreGraphics
import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// "Mantieni lo zoom": la scala scelta a mano passa alle pagine successive; tornare a 1 la
/// rilascia; da spento non registra niente.
struct ZoomLockTests {
    @Test func keepsTheScaleChosenByHand() {
        let lock = ZoomLock()
        lock.isEnabled = true
        lock.record(2.5)
        #expect(lock.scaleToApply == 2.5)
    }

    @Test func zoomingBackOutReleasesIt() {
        let lock = ZoomLock()
        lock.isEnabled = true
        lock.record(2.5)
        lock.record(1)
        #expect(lock.scaleToApply == nil)
    }

    @Test func doesNothingWhenOff() {
        let lock = ZoomLock()
        lock.record(3)
        #expect(lock.scaleToApply == nil)
        lock.isEnabled = true
        #expect(lock.scaleToApply == nil)
    }

    @Test func turningItOffStopsApplyingTheKeptScale() {
        let lock = ZoomLock()
        lock.isEnabled = true
        lock.record(2)
        lock.isEnabled = false
        #expect(lock.scaleToApply == nil)
    }
}
