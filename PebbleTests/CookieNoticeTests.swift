import WebKit
import XCTest

@testable import Pebble

/// Runs before `VoiceTests`, by its name: after "Read aloud" was ended there, WebKit tells nobody of
/// cookies any more, not even a listener that was there before. Why is not known yet.
@MainActor final class CookieNoticeTests: XCTestCase {
    private final class Listener: NSObject, WKHTTPCookieStoreObserver {
        var told = false
        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { told = true }
    }

    /// WebKit does not forget a page that went, and a later one can get the same place in memory.
    func testEveryNewPageHearsOfLogins() throws {
        let (defaults, name) = testDefaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: name) }
        for turn in 1...6 { guard try autoreleasepool(invoking: { try hears(turn, defaults) }) else { return } }
    }

    private func hears(_ turn: Int, _ defaults: UserDefaults) throws -> Bool {
        let store = WKWebsiteDataStore.default().httpCookieStore
        // A new value each time: one that is there already may be no change.
        let cookie = try cookie("other", UUID().uuidString)
        let data = FakeData([])
        let page = PebblePage(defaults: defaults, data: data)
        page.trust(try ServerAddress("http://localhost:1"))
        var changes = 0
        page.loginChanged = { changes += 1 }
        let other = Listener()
        store.add(other)
        defer { store.remove(other) }
        data.cookies = [try self.cookie(ServerAddress.loginName, "old")]
        let start = ContinuousClock.now
        XCTAssert(answered("setCookie") { store.setCookie(cookie, completionHandler: $0) })
        while changes == 0, .now - start < .seconds(5) { self.turn() }
        let inTime = changes > 0
        if !inTime {
            // It has failed. Late, never, or only our page?
            while changes == 0, .now - start < .seconds(20) { self.turn() }
            var isThere = false
            _ = answered("getAllCookies") { done in
                store.getAllCookies {
                    isThere = $0.contains { $0.value == cookie.value }
                    done()
                }
            }
            let verdict =
                other.told ? "OUR PAGE WAS NOT TOLD IN TIME" : "WEBKIT TOLD NOBODY, no statement about the app"
            XCTFail(
                """
                \(verdict). Page \(turn) told: \(changes > 0), another listener told: \(other.told), \
                cookie is there: \(isThere), after \((ContinuousClock.now - start) / .seconds(1)) s
                """)
        }
        _ = answered("deleteCookie") { store.delete(cookie, completionHandler: $0) }
        return inTime
    }

    private func cookie(_ name: String, _ value: String) throws -> HTTPCookie {
        try XCTUnwrap(HTTPCookie(properties: [.name: name, .value: value, .domain: "localhost", .path: "/"]))
    }
}
