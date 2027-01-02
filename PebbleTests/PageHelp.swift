import Foundation
import Testing
import WebKit
import XCTest

/// Into the log of the test run.
func note(_ text: String) { FileHandle.standardError.write(Data("\nNOTE \(text)\n".utf8)) }

/// Between two looks at something a test waits for. `Task.yield()` would keep the main thread busy,
/// which WebKit needs for its answers. Not `Task.sleep`: in CI on iOS 27 it perhaps never came back.
/// Throws when the test's time is up.
@MainActor func pause() async throws {
    try Task.checkCancellation()
    Sleeps.begin()
    await Waits.wait("pause, \(Test.current?.name ?? "")") { done in
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(15), execute: done)
    }
    try Task.checkCancellation()
}

/// Waits for WebKit's answer, at most 5 s. In CI on iOS 27 tests waited for ever although the page
/// and the main thread answered, perhaps for a lost answer of an `async` call. So this uses the
/// completion handler, and a run loop timer for the end. False, and a note, without an answer.
@MainActor func answered(
    _ question: String, line: Int = #line, _ ask: (@escaping @MainActor @Sendable () -> Void) -> Void
) async -> Bool {
    let test = Test.current?.name ?? ""
    var isInTime = false
    await Waits.wait("\(question), \(test) line \(line)") { done in
        let wait = Wait {
            if !$0 { note("NO ANSWER to <\(question)>, \(test) line \(line)") }
            isInTime = $0
            done()
        }
        ask { wait.end(true) }
    }
    return isInTime
}

/// Ends once: with the answer, or after 5 s.
@MainActor private final class Wait {
    private var timer: Timer?
    private let tell: (Bool) -> Void

    init(_ tell: @escaping (Bool) -> Void) {
        self.tell = tell
        let timer = Timer(timeInterval: 5, repeats: false) { [self] _ in MainActor.assumeIsolated { end(false) } }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func end(_ inTime: Bool) {
        guard let timer else { return }
        timer.invalidate()
        self.timer = nil
        tell(inTime)
    }
}

extension WKWebView {
    /// Nil also without an answer, which counts as "not yet". Throws the page's own error.
    func ask(_ script: String, line: Int = #line) async throws -> Any? {
        var (answer, problem): (Any?, (any Error)?)
        _ = await answered(script, line: line) { done in
            evaluateJavaScript(script) {
                (answer, problem) = ($0, $1); done()
            }
        }
        if let problem { throw problem }
        return answer
    }

    /// Does something to the page. Without an answer the test is red: it may not have happened.
    func act(_ script: String, line: Int = #line) async throws {
        var problem: (any Error)?
        let isDone = await answered(script, line: line) { done in
            evaluateJavaScript(script + "; 1") {
                problem = $1; done()
            }
        }
        if let problem { throw problem }
        #expect(isDone, "line \(line) did not happen")
    }
}

/// For tests that are not `async`.
@MainActor extension XCTestCase {
    /// Lets the main thread work for a moment. What the test touches is let go each time, or it
    /// would keep a page alive.
    func turn(for time: TimeInterval = 0.015) {
        let end = Date.now + time
        repeat { autoreleasepool { _ = RunLoop.main.run(mode: .default, before: end) } } while .now < end
    }

    /// Waits for an answer, at most 5 s. False, and a note, without one.
    func answered(
        _ question: String, line: Int = #line, _ ask: (@escaping @MainActor @Sendable () -> Void) -> Void
    ) -> Bool {
        var isDone = false
        autoreleasepool { ask { isDone = true } }
        let end = ContinuousClock.now + .seconds(5)
        while !isDone, .now < end { turn(for: 0.002) }
        if !isDone { note("NO ANSWER to <\(question)>, \(name) line \(line)") }
        return isDone
    }
}

/// A page that computes and answers nothing. WebKit keeps its process for as long as that takes,
/// so `end` stops it: it would take a processor from the tests after it.
@MainActor struct FrozenPage {
    private let process: pid_t

    init(_ view: WKWebView) {
        // Private, and only here in the tests.
        process = (view.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
        view.evaluateJavaScript(
            "const end = Date.now() + 40000; while (Date.now() < end) {}; 1", completionHandler: nil)
    }

    var isRunning: Bool { process > 1 && kill(process, 0) == 0 }

    func end() {
        // 0 and less would mean other processes too.
        guard process > 1 else { return note("frozen page: no process id, it ends by itself") }
        let ended = kill(process, SIGKILL) == 0
        note("frozen page: \(ended ? "ended early" : errno == ESRCH ? "was gone already" : "could not be ended")")
    }
}

/// Says in the log every 10 s where a slow test is.
@MainActor final class Steps {
    var now = "start"
    private var timer: Timer?

    init(_ test: String) {
        let start = ContinuousClock.now
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let now = self?.now else { return }
                note("\(test): still at \(now) after \((ContinuousClock.now - start) / .seconds(1)) s")
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    isolated deinit { timer?.invalidate() }
}
