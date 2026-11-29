import Foundation
import Combine

/// Progress of a whole-library move, observed by Settings. Written from the library queue,
/// published on main.
final class LibraryLocationMoveState: ObservableObject {
    @Published private(set) var direction: LibraryViewModel.LocationMoveDirection?
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private(set) var lastResult: LibraryViewModel.LocationMoveResult?

    private let lock = NSLock()
    private var running = false
    private var cancelRequested = false

    var isRunning: Bool { direction != nil }

    var isCancelRequested: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelRequested
    }

    /// False if a move is already running.
    func begin(_ direction: LibraryViewModel.LocationMoveDirection) -> Bool {
        lock.lock()
        guard !running else {
            lock.unlock()
            return false
        }
        running = true
        cancelRequested = false
        lock.unlock()
        onMain {
            self.direction = direction
            self.completed = 0
            self.total = 0
            self.lastResult = nil
        }
        return true
    }

    func requestCancel() {
        lock.lock()
        cancelRequested = true
        lock.unlock()
    }

    func report(completed: Int, total: Int) {
        onMain {
            self.completed = completed
            self.total = total
        }
    }

    func finish(_ result: LibraryViewModel.LocationMoveResult) {
        lock.lock()
        running = false
        cancelRequested = false
        lock.unlock()
        onMain {
            self.direction = nil
            self.lastResult = result
        }
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }
}
