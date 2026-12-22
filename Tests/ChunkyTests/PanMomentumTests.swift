#if os(iOS)
import UIKit
import Testing

@Suite("Inerzia della pagina ingrandita")
struct PanMomentumTests {
    private func coast(from velocity: CGPoint, seconds: Double, clamp: @escaping (CGPoint) -> CGPoint) -> (offset: CGPoint, velocity: CGPoint) {
        var state: (offset: CGPoint, velocity: CGPoint) = (CGPoint(x: 500, y: 500), velocity)
        let dt = 1.0 / 60
        for _ in 0..<Int(seconds / dt) {
            state = PanMomentum.advance(offset: state.offset, velocity: state.velocity, dt: dt, clamp: clamp)
        }
        return state
    }

    @Test("Dopo che il dito si alza la pagina continua a scorrere, rallentando come una scroll view")
    func coastsAndSlowsDown() {
        // v / -(1000 · ln 0.998) ≈ v / 2.0: where a scroll view stops from this speed.
        let result = coast(from: CGPoint(x: 0, y: 1500), seconds: 6, clamp: { $0 })
        let travelled = result.offset.y - 500
        #expect(abs(travelled - 749) < 40)
        #expect(hypot(result.velocity.x, result.velocity.y) < 20)
        #expect(result.offset.x == 500)
    }

    @Test("Contro il bordo si ferma su quell'asse e continua sull'altro")
    func edgeStopsOnlyThatAxis() {
        let result = coast(from: CGPoint(x: 800, y: 800), seconds: 2) { CGPoint(x: min($0.x, 600), y: $0.y) }
        #expect(result.offset.x == 600)
        #expect(result.velocity.x == 0)
        #expect(result.offset.y > 600)
        #expect(result.velocity.y > 0)
    }

    @Test("Un movimento lento non fa partire nessuna inerzia")
    @MainActor
    func slowDragDoesNotStart() {
        let scrollView = UIScrollView()
        let momentum = PanMomentum()
        momentum.start(on: scrollView, velocity: CGPoint(x: 30, y: 30))
        #expect(!momentum.isRunning)
        momentum.start(on: scrollView, velocity: CGPoint(x: 0, y: 900))
        #expect(momentum.isRunning)
        momentum.stop()
        #expect(!momentum.isRunning)
    }
}
#endif
