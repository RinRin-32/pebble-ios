import WebKit
import XCTest

/// XCTest runs before Swift Testing and goes by the name of the class, so this is the very first test.
/// The Swift Testing suites with web pages come after it, also where the classes below are left out.
@MainActor final class BeforeAllTests: XCTestCase {
    func testWebKitStarts() throws { try WebKitStart.wait() }
}

/// Once per run, before the first test that needs WebKit. On GitHub's busy Mac WebKit took a cookie
/// but told nobody and answered nothing for 50 s after the start, which says nothing about the app.
/// The listener and the cookie are its own, nothing of the app, and no test's claim or limit changes.
@MainActor enum WebKitStart {
    struct DidNotStart: Error, CustomStringConvertible {
        let description = "WEBKIT DID NOT START"
    }
    private final class Listener: NSObject, WKHTTPCookieStoreObserver {
        var told = false
        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { told = true }
    }
    private static let limit = Duration.seconds(90)
    private static var isAwaited = false

    static func wait() throws {
        guard !isAwaited else { return }
        isAwaited = true
        let start = ContinuousClock.now
        // The store that the app and the tests use. One of its own tells only of the first change.
        guard try isUp(WKWebsiteDataStore.default().httpCookieStore, until: start + limit) else {
            note("WEBKIT DID NOT START in \(limit)")
            throw DidNotStart()
        }
        note("WebKit is up after \((ContinuousClock.now - start) / .seconds(1)) s")
    }

    /// It takes a cookie, tells of it, deletes it and tells of that too, so no notice comes later.
    private static func isUp(_ store: WKHTTPCookieStore, until end: ContinuousClock.Instant) throws -> Bool {
        let listener = Listener()
        store.add(listener)
        defer { store.remove(listener) }
        while .now < end {
            // A new value each time: one that is there already may be no change.
            let cookie = try XCTUnwrap(
                HTTPCookie(properties: [
                    .name: "start", .value: UUID().uuidString, .domain: "localhost", .path: "/",
                ]))
            if hears(listener, { store.setCookie(cookie, completionHandler: $0) }),
                hears(listener, { store.delete(cookie, completionHandler: $0) })
            {
                return true
            }
            note("WebKit is not up yet")
        }
        return false
    }

    /// The answer and the notice, both within 5 s.
    private static func hears(
        _ listener: Listener, _ ask: (@escaping @MainActor @Sendable () -> Void) -> Void
    ) -> Bool {
        listener.told = false
        var isAnswered = false
        ask { isAnswered = true }
        let end = ContinuousClock.now + .seconds(5)
        while !(isAnswered && listener.told), .now < end {
            _ = RunLoop.main.run(mode: .default, before: .now + 0.015)
        }
        return isAnswered && listener.told
    }
}
