import WebKit
import XCTest

/// XCTest runs before Swift Testing and goes by the name of the class, so this is the very first test.
/// The Swift Testing suites with web pages come after it, also where the classes below are left out.
@MainActor final class BeforeAllTests: XCTestCase {
    func testWebKitStarts() { WebKitStart.wait() }
}

/// Once per run, before the first test that needs WebKit. On GitHub's busy Mac WebKit took a cookie
/// but told nobody and answered nothing for 50 s after the start, which says nothing about the app.
/// Page, listener and cookie are its own, nothing of the app, and no test's claim or limit changes.
/// It is no test itself: after 90 s it only says so. If WebKit is not up, the tests after it fail.
@MainActor enum WebKitStart {
    private final class Listener: NSObject, WKHTTPCookieStoreObserver {
        var told = false
        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { told = true }
    }
    private static let limit = Duration.seconds(90)
    private static var isAwaited = false

    static func wait() {
        guard !isAwaited else { return }
        isAwaited = true
        let start = ContinuousClock.now
        let hasStarted: Bool = autoreleasepool { Self.isUp(until: start + limit) }
        let time = (ContinuousClock.now - start) / .seconds(1)
        note(hasStarted ? "WebKit is up after \(time) s" : "WEBKIT DID NOT START in \(time) s, the tests go on")
    }

    /// A page is there, and WebKit takes a cookie, tells of it, deletes it and tells of that too, so
    /// no notice comes later.
    private static func isUp(until end: ContinuousClock.Instant) -> Bool {
        // In CI a wait without a page heard nothing for 90 s, and the next test, with one, at once.
        let view = WKWebView()
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.addSubview(view)
        defer { view.removeFromSuperview() }
        view.loadHTMLString("<p>start</p>", baseURL: nil)
        guard turns(until: end, { !view.isLoading }) else {
            note("WebKit has no page yet")
            return false
        }
        // The store that the app and the tests use. One of its own tells only of the first change.
        let store = WKWebsiteDataStore.default().httpCookieStore
        while .now < end {
            // A new value each time: one that is there already may be no change.
            let cookie = HTTPCookie(properties: [
                .name: "start", .value: UUID().uuidString, .domain: "localhost", .path: "/",
            ])!
            if hears("new cookie", store, { store.setCookie(cookie, completionHandler: $0) }),
                hears("deleted cookie", store, { store.delete(cookie, completionHandler: $0) })
            {
                return true
            }
        }
        return false
    }

    /// The answer and the notice, both within 5 s, and with a new listener each time.
    private static func hears(
        _ what: String, _ store: WKHTTPCookieStore, _ ask: (@escaping @MainActor @Sendable () -> Void) -> Void
    ) -> Bool {
        let listener = Listener()
        store.add(listener)
        defer { store.remove(listener) }
        var isAnswered = false
        ask { isAnswered = true }
        if turns(until: .now + .seconds(5), { isAnswered && listener.told }) { return true }
        note("WebKit is not up yet, \(what): answered \(isAnswered), told \(listener.told)")
        return false
    }

    private static func turns(until end: ContinuousClock.Instant, _ isSo: () -> Bool) -> Bool {
        while !isSo(), .now < end { _ = RunLoop.main.run(mode: .default, before: .now + 0.015) }
        return isSo()
    }
}
