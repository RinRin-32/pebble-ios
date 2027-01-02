import Foundation
import os

/// Like `Task.sleep`, with timers of the main queue: in CI on iOS 27 a Swift sleep perhaps did not
/// always come back, and it waits for a free thread, which the system may have blocked.
/// Throws at once when the task is cancelled.
func pause(for time: Duration) async throws { try await pause(until: .now + time) }

func pause(until end: ContinuousClock.Instant) async throws {
    let pause = Pause(until: end)
    await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in pause.begin { continuation.resume() } }
    } onCancel: {
        pause.finish()
    }
    try Task.checkCancellation()
}

/// Ends by the `ContinuousClock`, which goes on while the phone sleeps and knows no time of day.
/// No timer of the main queue follows that clock, so there are two, and each only looks at it:
/// one stands still while the phone sleeps, the other goes by the time of day. Set forward, that
/// one fires early and is started again. Set back, it is late, and the first one ends the pause.
/// Late is only a pause in which the phone slept and the clock was also set back, by at most the
/// shorter of the two.
final class Pause: Sendable {
    struct Timers: Sendable {
        typealias Timer = @Sendable (Duration, @escaping @Sendable () -> Void) -> Void
        var now: @Sendable () -> ContinuousClock.Instant = { .now }
        var awake: Timer = { DispatchQueue.main.asyncAfter(deadline: .now() + $0 / .seconds(1), execute: $1) }
        var timeOfDay: Timer = {
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + $0 / .seconds(1), execute: $1)
        }
    }
    private struct State {
        var done: (@Sendable () -> Void)?
        var isOver = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let end: ContinuousClock.Instant
    private let timers: Timers

    init(until end: ContinuousClock.Instant, timers: Timers = Timers()) { (self.end, self.timers) = (end, timers) }

    /// Calls `done` once, also if it was finished before.
    func begin(_ done: @escaping @Sendable () -> Void) {
        let isOver = state.withLock {
            if !$0.isOver { $0.done = done }
            return $0.isOver
        }
        if isOver { return done() }
        look(after: timers.awake)
        look(after: timers.timeOfDay)
    }

    func finish() {
        let done = state.withLock { state in
            defer { state = State(isOver: true) }
            return state.done
        }
        done?()
    }

    private func look(after timer: @escaping Timers.Timer) {
        timer(max(.zero, end - timers.now())) { [self] in
            guard !state.withLock({ $0.isOver }) else { return }
            if timers.now() >= end { finish() } else { look(after: timer) }
        }
    }
}
