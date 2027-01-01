import Foundation
import Testing
import WebKit

/// Into the log of the test run.
func note(_ text: String) { FileHandle.standardError.write(Data("\nNOTE \(text)\n".utf8)) }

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
    private var watch: Task<Void, Never>?

    init(_ test: String) {
        let start = ContinuousClock.now
        watch = Task { [weak self] in
            while (try? await Task.sleep(for: .seconds(10))) != nil, let now = self?.now {
                note("\(test): still at \(now) after \((ContinuousClock.now - start) / .seconds(1)) s")
            }
        }
    }
    isolated deinit { watch?.cancel() }
}

/// Only for the sampling run: says in a file which page's process gives no answer for 10 s.
@MainActor func answer<T>(of view: WKWebView, _ question: @MainActor () async throws -> T) async rethrows -> T {
    let (mark, start) = ("/tmp/pebble-silent-page", ContinuousClock.now)
    let process = (view.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
    let watch = Task {
        try await Task.sleep(for: .seconds(10))
        try? "\(process)".write(toFile: mark, atomically: true, encoding: .utf8)
        note("silent for 10 s: process \(process)")
    }
    defer {
        watch.cancel()
        if .now - start > .seconds(10) {
            try? FileManager.default.removeItem(atPath: mark)
            note("process \(process) answered after \((ContinuousClock.now - start) / .seconds(1)) s")
        }
    }
    return try await question()
}
