import Foundation
import Testing
import WebKit
import os

/// Tells "this machine stood still" from "our app did not end the voice chat". In CI whole tests
/// stood still, and not even their time limits came. So this is a plain thread: it needs neither
/// the main queue nor Swift's tasks, and ends the run if a test goes on after its limit of 60 s.
final class Watch: Sendable {
    private enum Clock: String, CaseIterable { case queue = "main queue", loop = "main run loop", sleep, page }
    private struct State {
        let start = ContinuousClock.now
        var locked: ContinuousClock.Instant?
        var asked: [Clock: ContinuousClock.Instant] = [:]
        /// Without an answer, since the lock if there was one.
        var longest: [Clock: Duration] = [:]
        var ended = false

        mutating func measure() {
            for (clock, time) in asked {
                longest[clock] = max(longest[clock] ?? .zero, .now - max(time, locked ?? time))
            }
        }
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let test = Test.current?.name ?? ""
    @MainActor weak var view: WKWebView?

    init() {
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

    func end() { state.withLock { $0.ended = true } }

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
        let (locked, longest) = state.withLock { ($0.locked != nil, $0.longest) }
        let times = Clock.allCases.map { "\($0.rawValue) \((longest[$0] ?? .zero).components.seconds) s" }
        let what =
            switch (locked, stood) {
            case (false, true): "STOOD STILL BEFORE THE LOCK, no statement about the app"
            case (false, false): "Not ready for the lock, and nothing stood still"
            case (true, true): "THE APP DID NOT END VOICE, and something stood still"
            case (true, false): "THE APP DID NOT END VOICE"
            }
        return "\(what). Longest without an answer: \(times.joined(separator: ", "))"
    }

    private func look() {
        let free = state.withLock { state in
            state.measure()
            let free = [Clock.queue, .loop, .sleep].filter { state.asked[$0] == nil }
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
