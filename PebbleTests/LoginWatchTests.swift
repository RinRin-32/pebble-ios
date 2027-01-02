import WebKit
import XCTest

@testable import Pebble

/// WebKit's own notices. After a page on the screen made a sound, as for "Read aloud", it tells of no
/// changed cookie until the app starts again (iOS 26.4, also without our app). So this has to run
/// before every test with sound. XCTest goes by the name of the class, and this one is the first.
@MainActor final class CookieListenerTests: XCTestCase {
    override nonisolated func setUpWithError() throws { MainActor.assumeIsolated { WebKitStart.wait() } }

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
        defer {
            // Its notice must not reach the page of the next test. Whether it comes is no claim here.
            other.told = false
            _ = answered("deleteCookie") { store.delete(cookie, completionHandler: $0) }
            let end = ContinuousClock.now + .seconds(5)
            while !other.told, .now < end { self.turn() }
            store.remove(other)
        }
        data.cookies = [try self.cookie(ServerAddress.loginName, "old")]
        let start = ContinuousClock.now
        XCTAssert(answered("setCookie") { store.setCookie(cookie, completionHandler: $0) })
        while changes == 0, .now - start < .seconds(5) { self.turn() }
        if changes == 0 {
            // It has failed. Late, never, or only our page?
            while changes == 0, .now - start < .seconds(20) { self.turn() }
            XCTFail(
                "\(other.told ? "OUR PAGE WAS NOT TOLD IN TIME" : "WEBKIT TOLD NOBODY"). Page \(turn) told: "
                    + "\(changes > 0), after \((ContinuousClock.now - start) / .seconds(1)) s")
            return false
        }
        return true
    }
}

/// The app looks for the login itself, because WebKit does not always tell.
@MainActor final class LoginWatchTests: XCTestCase {
    override nonisolated func setUpWithError() throws { MainActor.assumeIsolated { WebKitStart.wait() } }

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

    /// WebKit says nothing here, also not late about a cookie of an earlier test.
    func testTheAppLooksForTheLoginItself() throws {
        let login = try cookie(ServerAddress.loginName, "one")
        let data = FakeData([])
        let model = model(data)
        model.page.view.configuration.websiteDataStore.httpCookieStore.remove(model.page)
        defer { SharedLogin.delete() }
        turn(for: 0.2)
        data.cookies = [login]
        until("the login is found") { model.page.hasLogin && SharedLogin.read() != nil }
        data.cookies = []
        until("the logout is found, also for the share sheet") { !model.page.hasLogin && SharedLogin.read() == nil }
        XCTAssertEqual(changes, 2)
        // A look that is under way when the app goes behind is finished, and what it finds counts.
        data.answers = 0
        until("a look is under way") { data.isAsked }
        model.phaseChanged(.background)
        data.cookies = [login]
        data.answerAll()
        until("it is finished") { model.page.hasLogin && SharedLogin.read() != nil }
        XCTAssertEqual(changes, 3)
        // Behind no new one begins, and in front again one does at once.
        var questions = 0
        data.asked = { questions += 1 }
        data.cookies = []
        turn(for: 0.3)
        XCTAssertEqual(questions, 0)
        XCTAssertEqual(changes, 3)
        model.phaseChanged(.active)
        until("the logout is found in front") { !model.page.hasLogin && SharedLogin.read() == nil }
        XCTAssertEqual(changes, 4)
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

    /// That there was no login is known too, so the first one is a change.
    func testALoginAfterNoneIsToldToWhoAsks() throws {
        let data = FakeData([])
        let page = PebblePage(defaults: testDefaults().0, data: data)
        page.trust(address)
        page.loginChanged = { [unowned self] in changes += 1 }
        page.lookForLogin()
        turn(for: 0.2)
        data.cookies = [try cookie(ServerAddress.loginName, "one")]
        var login: String?
        Task { login = await page.login(for: address) }
        until("answer") { login != nil }
        XCTAssertEqual(changes, 1)
    }

    /// WebKit never answers one question.
    func testALostAnswerDoesNotEndTheLooking() throws {
        let data = FakeData([])
        let model = model(data)
        defer { SharedLogin.delete() }
        turn(for: 0.2)
        data.answers = 0
        turn(for: 0.2)
        data.answers = .max
        data.cookies = [try cookie(ServerAddress.loginName, "one")]
        model.phaseChanged(.background)
        model.phaseChanged(.active)
        until("the login is found") { model.page.hasLogin }
    }

    /// As with "Read aloud", and with WebKit's own cookies.
    func testALogoutAfterASoundIsNoticed() throws {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let login = try cookie(ServerAddress.loginName, UUID().uuidString)
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        let window = try XCTUnwrap(windows.first)
        // Without any page iOS gives WebKit's network process only time that is left over. On GitHub's
        // busy Mac it then answered nothing for 5 s.
        let first = WKWebView()
        window.addSubview(first)
        defer { first.removeFromSuperview() }
        first.loadHTMLString("<p>first</p>", baseURL: nil)
        until("a page is there") { !first.isLoading }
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
        window.addSubview(view)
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

@MainActor extension XCTestCase {
    fileprivate func cookie(_ name: String, _ value: String) throws -> HTTPCookie {
        try XCTUnwrap(HTTPCookie(properties: [.name: name, .value: value, .domain: "localhost", .path: "/"]))
    }
}
