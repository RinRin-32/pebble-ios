import Foundation
import Testing
import os

@testable import Pebble

/// On iOS 27 a Swift sleep perhaps does not always come back, and nothing in the app may hang on one.
@Test func theAppHasNoSwiftSleeps() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    var found: [String] = []
    for folder in ["Pebble", "PebbleShare", "Shared"] {
        let files = try #require(
            FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            found += lines.filter { $0.contains("Task.sleep(") }.map {
                "\(file.lastPathComponent): \($0.trimmingCharacters(in: .whitespaces))"
            }
        }
    }
    #expect(found == [])
}

@Test(.timeLimit(.minutes(1))) func aPauseTakesItsTime() async throws {
    let start = ContinuousClock.now
    try await pause(for: .milliseconds(50))
    #expect(.now - start >= .milliseconds(50))
}

@Test(.timeLimit(.minutes(1)), arguments: [false, true]) func aCancelledPauseEndsAtOnce(hasBegun: Bool) async throws {
    let start = ContinuousClock.now
    let waits = Task { try await pause(for: .seconds(3600)) }
    if hasBegun { try await pause() }
    waits.cancel()
    await #expect(throws: CancellationError.self) { try await waits.value }
    #expect(.now - start < .seconds(10))
}

/// A phone that can sleep and whose clock can be set, second by second.
private final class FakePhone: Sendable {
    private enum Kind { case awake, timeOfDay }
    private struct State {
        let start = ContinuousClock.now
        /// Seconds: since the start, those without sleep, and the time of day.
        var (all, awake, timeOfDay) = (0, 0, 0)
        var timers: [(kind: Kind, at: Double, action: @Sendable () -> Void)] = []
    }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    var start: ContinuousClock.Instant { state.withLock { $0.start } }
    var timers: Pause.Timers {
        .init(
            now: { [state] in state.withLock { $0.start + .seconds($0.all) } },
            awake: { [self] in add(.awake, $0, $1) }, timeOfDay: { [self] in add(.timeOfDay, $0, $1) })
    }

    private func add(_ kind: Kind, _ time: Duration, _ action: @escaping @Sendable () -> Void) {
        state.withLockUnchecked {
            $0.timers.append((kind, Double(kind == .awake ? $0.awake : $0.timeOfDay) + time / .seconds(1), action))
        }
    }

    func setClock(by seconds: Int) {
        state.withLockUnchecked { $0.timeOfDay += seconds }
        fire()
    }

    func wait(_ seconds: Int, asleep: Bool = false) {
        for _ in 0..<seconds {
            state.withLockUnchecked {
                $0.all += 1
                $0.timeOfDay += 1
                if !asleep { $0.awake += 1 }
            }
            // A phone that sleeps runs nothing. What is due comes when it wakes.
            if !asleep { fire() }
        }
        fire()
    }

    private func fire() {
        let due = state.withLockUnchecked { state in
            let (awake, timeOfDay) = (Double(state.awake), Double(state.timeOfDay))
            let all = state.timers
            state.timers = all.filter { $0.at > ($0.kind == .awake ? awake : timeOfDay) }
            return all.filter { $0.at <= ($0.kind == .awake ? awake : timeOfDay) }.map(\.action)
        }
        due.forEach { $0() }
    }
}

enum Happening: CaseIterable { case nothing, sleep, setForward, setBack, sleepAndSetForward }

/// A pause of 60 s. After 10 s something happens; it ends after 60 s all the same.
@Test(arguments: Happening.allCases) func aPauseGoesByTheTimeThatPassed(_ happening: Happening) {
    let phone = FakePhone()
    let ends = OSAllocatedUnfairLock(initialState: 0)
    Pause(until: phone.start + .seconds(60), timers: phone.timers).begin { ends.withLock { $0 += 1 } }
    phone.wait(10)
    if [.sleep, .sleepAndSetForward].contains(happening) { phone.wait(40, asleep: true) } else { phone.wait(40) }
    if [.setForward, .sleepAndSetForward].contains(happening) { phone.setClock(by: 3600) }
    if happening == .setBack { phone.setClock(by: -3600) }
    phone.wait(9)
    #expect(ends.withLock { $0 } == 0, "not early")
    phone.wait(1)
    #expect(ends.withLock { $0 } == 1, "not late")
    phone.wait(7200)
    #expect(ends.withLock { $0 } == 1, "once")
}

/// It is over when the phone wakes, not a while later.
@Test func aPauseThatEndedInTheSleepEndsAtTheWaking() {
    let phone = FakePhone()
    let ends = OSAllocatedUnfairLock(initialState: 0)
    Pause(until: phone.start + .seconds(60), timers: phone.timers).begin { ends.withLock { $0 += 1 } }
    phone.wait(300, asleep: true)
    #expect(ends.withLock { $0 } == 1)
}
