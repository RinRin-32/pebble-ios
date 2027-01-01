import WebKit
import XCTest

@testable import Pebble

/// WebKit tells of a changed cookie, but of none any more after a page on the screen made a sound, as
/// for "Read aloud". That is so in iOS 26.4 without anything of the app, until the app starts again.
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
        if changes == 0 {
            // Nobody was told: then the page has to find it itself.
            if !other.told { page.lookForLogin() }
            let end = ContinuousClock.now + .seconds(5)
            while !other.told, changes == 0, .now < end { self.turn() }
            XCTAssert(
                changes > 0,
                "\(other.told ? "OUR PAGE WAS NOT TOLD" : "OUR PAGE FOUND NO LOGIN"). Page \(turn), "
                    + "after \((ContinuousClock.now - start) / .seconds(1)) s")
            if changes > 0 { note("WebKit told nobody, page \(turn) found the login itself") }
        }
        _ = answered("deleteCookie") { store.delete(cookie, completionHandler: $0) }
        return changes > 0
    }

    private func cookie(_ name: String, _ value: String) throws -> HTTPCookie {
        try XCTUnwrap(HTTPCookie(properties: [.name: name, .value: value, .domain: "localhost", .path: "/"]))
    }

    private var changes = 0
    private let address = try! ServerAddress("http://localhost:59999")

    /// In front at first, and it looks every 50 ms.
    private func model(_ data: any WebData) -> AppModel {
        let (defaults, name) = testDefaults()
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        let settings = Settings(defaults: defaults)
        let phone = Phone(timeBehind: { _ in .invalid }, lookForLogin: 0.05, notices: NotificationCenter())
        let model = AppModel(settings: settings, data: data, phone: phone)
        settings.use(address)
        settings.sharing = true
        model.page.trust(address)
        let tell = model.page.loginChanged
        model.page.loginChanged = { [unowned self] in
            changes += 1
            tell()
        }
        model.phaseChanged(.active)
        return model
    }
    private func until(_ what: String, line: UInt = #line, _ isSo: () -> Bool) {
        let end = ContinuousClock.now + .seconds(5)
        while !isSo(), .now < end { turn() }
        XCTAssert(isSo(), what, line: line)
    }

    /// WebKit says nothing here.
    func testTheAppLooksForTheLoginItself() throws {
        let login = try cookie(ServerAddress.loginName, "one")
        let data = FakeData([])
        let model = model(data)
        defer { SharedLogin.delete() }
        turn(for: 0.2)
        data.cookies = [login]
        until("the login is found") { model.page.hasLogin && SharedLogin.read() != nil }
        data.cookies = []
        until("the logout is found, also for the share sheet") { !model.page.hasLogin && SharedLogin.read() == nil }
        XCTAssertEqual(changes, 2)
        // Behind it does not look, and in front again it does at once.
        model.phaseChanged(.background)
        data.cookies = [login]
        turn(for: 0.3)
        XCTAssertEqual(changes, 2)
        model.phaseChanged(.active)
        until("the login is found in front") { model.page.hasLogin }
        XCTAssertEqual(changes, 3)
    }

    /// Who asks for the login, as Siri does, may be the first to see that it has changed.
    func testAChangeSeenWhileAskingIsTold() throws {
        let data = FakeData([try cookie(ServerAddress.loginName, "one")])
        let page = PebblePage(defaults: testDefaults().0, data: data)
        page.trust(address)
        page.loginChanged = { [unowned self] in changes += 1 }
        func ask() {
            var isDone = false
            Task {
                _ = await page.login(for: address)
                isDone = true
            }
            until("answer") { isDone }
        }
        ask()
        ask()
        XCTAssertEqual(changes, 0, "the first answer is no change")
        data.cookies = []
        ask()
        ask()
        XCTAssertEqual(changes, 1)
    }

    /// As with "Read aloud", and with WebKit's own cookies.
    func testALogoutAfterASoundIsNoticed() throws {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let login = try cookie(ServerAddress.loginName, UUID().uuidString)
        // The app's own tests leave a login in the simulator.
        XCTAssert(
            answered("delete old logins") { done in
                store.getAllCookies { cookies in
                    let old = cookies.filter { $0.name == ServerAddress.loginName && $0.domain == "localhost" }
                    guard !old.isEmpty else { return done() }
                    var left = old.count
                    for cookie in old {
                        store.delete(cookie) {
                            left -= 1
                            if left == 0 { done() }
                        }
                    }
                }
            })
        let model = model(WebKitData())
        let view = model.page.view
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        try XCTUnwrap(windows.first).addSubview(view)
        defer {
            view.removeFromSuperview()
            SharedLogin.delete()
        }
        view.loadHTMLString(VoiceTests.reading, baseURL: address.url)
        until("page ready") { !view.isLoading }
        turn(for: 0.3)
        XCTAssertFalse(model.page.hasLogin, "logged out at first")
        XCTAssert(answered("setCookie") { store.setCookie(login, completionHandler: $0) })
        until("the login is noticed") { model.page.hasLogin && SharedLogin.read() != nil }
        XCTAssert(answered("deleteCookie") { store.delete(login, completionHandler: $0) })
        until("the logout is noticed") { !model.page.hasLogin && SharedLogin.read() == nil }
        XCTAssertEqual(changes, 2)
    }
}
