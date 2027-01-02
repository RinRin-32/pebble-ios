import Foundation
import Testing
import WebKit
import os

/// Tells "this machine stood still" from "our app did not end the voice chat". In CI whole tests
/// stood still, and not even their time limits came. So this is a plain thread: it needs neither
/// the main queue nor Swift's tasks, and ends the run if a test goes on after its limit of 60 s.
/// A `task` waits like an `async` test: is it run again after `resume`?
final class Watch: Sendable {
    private enum Clock: String, CaseIterable { case queue = "main queue", loop = "main run loop", sleep, task, page }
    private struct State {
        let start = ContinuousClock.now
        var locked: ContinuousClock.Instant?
        var asked: [Clock: ContinuousClock.Instant] = [:]
        /// Without an answer, since the lock if there was one.
        var longest: [Clock: Duration] = [:]
        var ended = false
        var step = "start"
        var stepBegan = ContinuousClock.now
        var isPausing = false

        mutating func measure() {
            for (clock, time) in asked {
                longest[clock] = max(longest[clock] ?? .zero, .now - max(time, locked ?? time))
            }
        }
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let test: String
    @MainActor weak var view: WKWebView?

    init(_ test: String) {
        self.test = test
        let thread = Thread { [self] in
            while !state.withLock({ $0.ended }) {
                look()
                if state.withLock({ .now - $0.start > .seconds(70) }) {
                    note("\(test) does not end. \(verdict)")
                    Thread.sleep(forTimeInterval: 1)
                    _exit(1)
                }
                Thread.sleep(forTimeInterval: 1)
            }
        }
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// What the test waits for now, so that a hang names its place.
    func step(_ name: String) {
        let time = state.withLock { state in
            (state.step, state.stepBegan, state.isPausing) = (name, .now, false)
            return state.stepBegan - state.start
        }
        note("\(test) waits for <\(name)>, after \(time / .seconds(1)) s")
    }

    /// Between two questions. A hang here is not one of WebKit.
    func pausing(_ isPausing: Bool) { state.withLock { $0.isPausing = isPausing } }

    func end() {
        state.withLock { $0.ended = true }
        if let missing = Sleeps.missing { note("\(test) is over. \(missing)") }
    }

    /// From here on the app has to act, and nothing excuses it.
    func lock() {
        state.withLock {
            $0.measure()
            ($0.locked, $0.longest) = (.now, [:])
        }
    }

    /// What did not answer for 10 s. A page may be meant to.
    func stoodStill(besidesThePage: Bool = false) -> Bool {
        state.withLock {
            $0.measure()
            return $0.longest.contains { $0.value >= .seconds(10) && !(besidesThePage && $0.key == .page) }
        }
    }

    var verdict: String {
        let stood = stoodStill()
        let (locked, longest, step, time) = state.withLock {
            ($0.locked != nil, $0.longest, $0.step + ($0.isPausing ? ", in a pause" : ""), .now - $0.stepBegan)
        }
        let times = Clock.allCases.map { "\($0.rawValue) \((longest[$0] ?? .zero).components.seconds) s" }
        let what =
            switch (locked, stood) {
            case (false, true): "STOOD STILL BEFORE THE LOCK, no statement about the app"
            case (false, false): "Not ready for the lock, and nothing stood still"
            case (true, true): "THE APP DID NOT END VOICE, and something stood still"
            case (true, false): "THE APP DID NOT END VOICE"
            }
        let place = "Waited for <\(step)> for \(time.components.seconds) s"
        return "\(what). \(place). Longest without an answer: \(times.joined(separator: ", ")). "
            + (Sleeps.missing ?? "Every Swift sleep came back") + ". " + (Waits.stuck ?? "No Swift task stood still")
    }

    private func look() {
        let free = state.withLock { state in
            state.measure()
            let free = [Clock.queue, .loop, .sleep, .task].filter { state.asked[$0] == nil }
            for clock in free { state.asked[clock] = .now }
            return free
        }
        for clock in free {
            switch clock {
            case .queue:
                DispatchQueue.main.async { [self] in
                    answered(.queue)
                    MainActor.assumeIsolated { askPage() }
                }
            case .loop:
                CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { [self] in
                    answered(.loop)
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            case .sleep:
                Task.detached { [self] in
                    try? await Task.sleep(for: .milliseconds(15))
                    answered(.sleep)
                }
            case .task:
                Task { @MainActor [self] in
                    await Waits.wait("watch") { done in DispatchQueue.main.async(execute: done) }
                    answered(.task)
                }
            case .page: break
            }
        }
    }

    @MainActor private func askPage() {
        guard let view, state.withLock({ $0.asked[.page] == nil && !$0.ended }) else { return }
        state.withLock { $0.asked[.page] = .now }
        view.evaluateJavaScript("1") { [self] _, _ in answered(.page) }
    }

    private func answered(_ clock: Clock) {
        state.withLock {
            $0.measure()
            $0.asked[clock] = nil
        }
    }
}

/// A Swift sleep beside each pause of a test, as often as the tests used to sleep themselves. No
/// test waits for it. One that is still missing many tests later was lost.
enum Sleeps {
    private struct State {
        var begun = 0
        var open: [Int: (since: ContinuousClock.Instant, test: String)] = [:]
    }
    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func begin() {
        let test = Test.current?.name ?? ""
        let number = state.withLock { state in
            state.begun += 1
            state.open[state.begun] = (.now, test)
            return state.begun
        }
        Task.detached {
            try? await Task.sleep(for: .milliseconds(15))
            state.withLock { $0.open[number] = nil }
        }
    }

    /// What did not come back for 5 s.
    static var missing: String? {
        let (begun, late) = state.withLock { state in
            (state.begun, state.open.filter { .now - $0.value.since > .seconds(5) })
        }
        guard let first = late.min(by: { $0.key < $1.key }) else { return nil }
        let time = (ContinuousClock.now - first.value.since).components.seconds
        return "SWIFT SLEEP MISSING: \(late.count) of \(begun), the first is number \(first.key) "
            + "from \(first.value.test), for \(time) s"
    }
}

/// Every wait of an `async` test: asked, resumed by the answer or a timer, run again. A plain thread
/// says in the log which of them is missing after 10 s. So "no answer" and "the answer came, but
/// the waiting task did not go on" can be told apart.
enum Waits {
    private struct Wait {
        let what: String
        let asked = ContinuousClock.now
        var resumed: ContinuousClock.Instant?
        var isNoted = false

        var missing: String {
            if let resumed { return "RESUMED BUT NOT RUN for \(Waits.seconds(since: resumed)) s: <\(what)>" }
            return "NEITHER ANSWER NOR TIMER for \(Waits.seconds(since: asked)) s: <\(what)>"
        }
        var isStuck: Bool { .now - (resumed ?? asked) > .seconds(10) }
    }
    private struct State {
        var begun = 0
        var open: [Int: Wait] = [:]
    }
    private static let state = OSAllocatedUnfairLock(initialState: State())
    private static let looking: Void = {
        let thread = Thread {
            while true {
                Thread.sleep(forTimeInterval: 1)
                let stuck = state.withLock { state in
                    let new = state.open.filter { $0.value.isStuck && !$0.value.isNoted }
                    for number in new.keys { state.open[number]?.isNoted = true }
                    return new.values.map(\.missing)
                }
                stuck.forEach { note($0) }
            }
        }
        thread.qualityOfService = .userInitiated
        thread.start()
    }()

    /// `begin` gets what has to be called once, when the wait is over.
    @MainActor static func wait(_ what: String, _ begin: (@escaping @Sendable () -> Void) -> Void) async {
        _ = looking
        let number = state.withLock { state in
            state.begun += 1
            state.open[state.begun] = Wait(what: what)
            return state.begun
        }
        await withCheckedContinuation { continuation in
            begin {
                state.withLock { $0.open[number]?.resumed = .now }
                continuation.resume()
            }
        }
        let wait = state.withLock { $0.open.removeValue(forKey: number) }
        if let wait, wait.isNoted {
            note("went on after all, \(seconds(since: wait.asked)) s after the question: <\(what)>")
        }
    }

    static var stuck: String? {
        let stuck = state.withLock { $0.open.filter(\.value.isStuck).sorted { $0.key < $1.key }.map(\.value.missing) }
        return stuck.isEmpty ? nil : stuck.joined(separator: ", ")
    }

    private static func seconds(since time: ContinuousClock.Instant) -> Int64 { (.now - time).components.seconds }
}
