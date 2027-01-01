import Foundation
import os

/// Like `Task.sleep`, with a timer of the main queue: in CI on iOS 27 a Swift sleep perhaps did not
/// always come back, and it waits for a free thread, which the system may have blocked.
/// Throws at once when the task is cancelled.
func pause(for time: Duration) async throws {
    let pause = Pause()
    await withTaskCancellationHandler {
        await withCheckedContinuation { pause.begin($0, time) }
    } onCancel: {
        pause.end()
    }
    try Task.checkCancellation()
}

private final class Pause: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Void, Never>?
        var isOver = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func begin(_ continuation: CheckedContinuation<Void, Never>, _ time: Duration) {
        let isOver = state.withLock {
            if !$0.isOver { $0.continuation = continuation }
            return $0.isOver
        }
        // Cancelled before it began.
        if isOver { return continuation.resume() }
        DispatchQueue.main.asyncAfter(deadline: .now() + time / .seconds(1)) { self.end() }
    }

    func end() {
        let continuation = state.withLock {
            defer { $0 = State(isOver: true) }
            return $0.continuation
        }
        continuation?.resume()
    }
}
