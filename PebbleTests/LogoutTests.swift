import Foundation
import Testing
import WebKit

@testable import Pebble

/// What the pages stored, without WebKit. It can stop answering.
@MainActor final class FakeData: WebData {
    var cookies: [HTTPCookie]
    /// How many more questions it answers. The others wait for `answerAll`.
    var answers = Int.max
    var asked: () -> Void = {}
    private(set) var removedAll = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ cookies: [HTTPCookie] = []) { self.cookies = cookies }

    func allCookies() async -> [HTTPCookie] {
        asked()
        await answer()
        return cookies
    }
    func deleteCookie(_ cookie: HTTPCookie) async {
        await answer()
        cookies.removeAll { $0 == cookie }
    }
    func removeAll() async {
        await answer()
        removedAll += 1
    }
    func answerAll() {
        answers = .max
        waiting.forEach { $0.resume() }
        waiting = []
    }
    func answerFirst() { waiting.removeFirst().resume() }
    private func answer() async {
        guard answers == 0 else {
            answers -= 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }
}

@MainActor @Suite(.serialized) struct LogoutTests {
    let defaults: UserDefaults
    let old = try! ServerAddress("http://localhost:1")
    private let new = try! ServerAddress("http://localhost:2")
    /// Every limit is over at once.
    private let noTime = Limit { _, action in Task { action() } }
    /// No limit is ever over.
    let muchTime = Limit { _, _ in }

    init() {
        let name: String
        (defaults, name) = testDefaults()
        defaults.removePersistentDomain(forName: name)
    }

    func login(_ value: String = "old") -> HTTPCookie {
        HTTPCookie(properties: [
            .name: ServerAddress.loginName, .value: value, .domain: "localhost", .path: "/",
            .expires: Date.now + 3600,
        ])!
    }

    private func model(_ data: FakeData, _ limit: Limit) -> AppModel {
        let settings = Settings(defaults: defaults)
        settings.use(old)
        return AppModel(settings: settings, data: data, limit: limit)
    }

    func removal(_ data: FakeData, _ limit: Limit) -> LoginRemoval {
        LoginRemoval(data: data, limit: limit, defaults: defaults)
    }

    /// Cookies do not know ports, so the old login would go to the new server.
    @Test(.timeLimit(.minutes(1))) func aNewAddressDoesNotGetTheOldLogin() async {
        let data = FakeData([login()])
        let model = model(data, Limit())
        #expect(await model.page.login(for: new) != nil)
        await model.use(new)
        #expect(await model.page.login(for: new) == nil)
        #expect(model.settings.address == new)
        #expect(data.removedAll == 1)
    }

    @Test(.timeLimit(.minutes(1))) func withoutAnAnswerNobodyIsLoggedOut() async {
        let data = FakeData([login()])
        let stuck = model(data, noTime)
        data.answers = 0
        await stuck.use(new)
        #expect(stuck.settings.address == old)
        #expect(stuck.page.couldNotLogOut)
        // The login that is still there is not used.
        data.answerAll()
        #expect(await stuck.page.login(for: old) == nil)
        #expect(data.cookies.count == 1)
        stuck.page.reload()
        #expect(stuck.page.view.url != old.url)

        // Opened again: it goes before the first page and the connection.
        let again = AppModel(settings: Settings(defaults: defaults), data: data, limit: muchTime)
        #expect(await again.page.login(for: old) == nil)
        var pages: [URL?] = []
        data.asked = { pages.append(again.page.view.url) }
        await again.starting?.value
        #expect(pages.first == .some(nil))
        #expect(data.cookies.isEmpty)
        #expect(!again.page.couldNotLogOut)
    }

    @Test(.timeLimit(.minutes(1))) func aStartWithoutAnAnswerOpensNothing() async {
        let data = FakeData([login()])
        data.answers = 0
        _ = await removal(data, noTime).begin(old)
        let settings = Settings(defaults: defaults)
        settings.use(old)
        let model = AppModel(settings: settings, data: data, limit: noTime)
        await model.starting?.value
        #expect(model.page.couldNotLogOut)
        #expect(model.page.view.url == nil)
        model.page.reload()
        #expect(model.page.view.url == nil)
    }

    /// Logged in again after a logout, then a start at which WebKit does not answer.
    private func stuckStart(_ data: FakeData) async -> AppModel {
        #expect(await removal(data, muchTime).begin(old))
        await removal(data, muchTime).finish(old)
        data.cookies = [login("newer")]
        data.answers = 0
        let stuck = model(data, noTime)
        // Nor can the page be loaded while the old login may still be there.
        stuck.page.reload()
        #expect(stuck.page.view.url == nil)
        await stuck.starting?.value
        #expect(stuck.page.couldNotLogOut)
        return stuck
    }

    @Test(.timeLimit(.minutes(1))) func aNewAddressAfterAStuckStart() async {
        let data = FakeData([login()])
        let stuck = await stuckStart(data)
        await stuck.use(new)
        #expect(stuck.settings.address == old)
        #expect(stuck.page.couldNotLogOut)
        data.answerAll()
        await stuck.use(new)
        #expect(stuck.settings.address == new)
        #expect(await stuck.page.login(for: new) == nil)
        #expect(data.cookies.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aLogoutAfterAStuckStart() async {
        let data = FakeData([login()])
        let stuck = await stuckStart(data)
        await stuck.logOut()
        #expect(stuck.page.couldNotLogOut)
        data.answerAll()
        let again = AppModel(settings: Settings(defaults: defaults), data: data, limit: muchTime)
        await again.starting?.value
        #expect(await again.page.login(for: old) == nil)
        #expect(data.cookies.isEmpty)
    }

    /// The first one ends early because of the second, which gets no answer.
    @Test(.timeLimit(.minutes(1))) func ofTwoLogoutsNoneIsDoneWithoutAnAnswer() async throws {
        let data = FakeData([login()])
        data.answers = 0
        var limits: [@MainActor () -> Void] = []
        let removal = removal(data, Limit { _, action in limits.append(action) })
        let first = Task { await removal.begin(old) }
        while limits.count < 1 { try await pause() }
        for _ in 0..<50 { await Task.yield() }
        let second = Task { await removal.begin(old) }
        while limits.count < 2 { try await pause() }
        for _ in 0..<50 { await Task.yield() }
        data.answerFirst()
        #expect(await !first.value)
        limits[1]()
        #expect(await !second.value)
        #expect(data.cookies.count == 1)
        data.answerAll()
    }

    /// A second tap while the first one works.
    @Test(.timeLimit(.minutes(1))) func aSecondLogoutIsIgnored() async throws {
        let data = FakeData([login()])
        let model = model(data, muchTime)
        var asked = 0
        data.answers = 0
        let first = Task { await model.use(new) }
        while !model.isLeaving { try await pause() }
        data.asked = { asked += 1 }
        await model.logOut()
        await model.use(old)
        #expect(asked <= 1)
        data.answerAll()
        await first.value
        #expect(!model.isLeaving)
        #expect(model.settings.address == new)
        #expect(data.cookies.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aLateAnswerDeletesNoNewLogin() async {
        let data = FakeData([login()])
        data.answers = 0
        let removal = removal(data, noTime)
        #expect(await !removal.begin(old))
        data.cookies = [login("new")]
        data.answerAll()
        for _ in 0..<100 { await Task.yield() }
        #expect(data.cookies.map(\.value) == ["new"])
        #expect(removal.isPending)
    }

    /// WebKit said "deleted" and the app was closed before that was on the disk.
    @Test(.timeLimit(.minutes(1))) func closedInTheMiddle() async {
        let data = FakeData([login()])
        let first = removal(data, muchTime)
        #expect(await first.begin(old))
        await first.finish(old)
        #expect(data.cookies.isEmpty)

        data.cookies = [login(), login("new")]
        let second = removal(data, muchTime)
        #expect(await second.finishEarlier())
        #expect(data.cookies.map(\.value) == ["new"])
        #expect(second.isPending)

        let third = removal(data, muchTime)
        #expect(await third.finishEarlier())
        #expect(data.cookies.map(\.value) == ["new"])
        #expect(!removal(data, muchTime).isPending)
    }

    /// Siri can start the app, before an old login is gone.
    @Test(.timeLimit(.minutes(1))) func aQuestionNeverUsesAnOldLogin() async {
        let data = FakeData([login()])
        #expect(await removal(data, muchTime).begin(old))
        data.cookies = [login()]
        let settings = Settings(defaults: defaults)
        settings.use(old)
        settings.shortcuts = true
        let model = AppModel(settings: settings, data: data, limit: muchTime)
        await #expect(throws: AskProblem.loggedOut) { try await model.ask("Hello") }
        #expect(data.cookies.isEmpty)
    }

    /// The page may have renewed the login while it ended.
    @Test(.timeLimit(.minutes(1))) func theLoginIsRemovedAgainAfterThePageEnded() async throws {
        let data = FakeData([login()])
        let page = PebblePage(defaults: defaults, data: data)
        page.trust(old)
        page.view.loadHTMLString("<p>old</p>", baseURL: old.url)
        while page.view.isLoading { try await pause() }
        var pages: [URL?] = []
        data.asked = {
            pages.append(page.view.url)
            if pages.count == 2 { data.cookies = [login("renewed")] }
        }
        #expect(await page.forget())
        #expect(pages.first == old.url)
        #expect(pages.count == 2 && pages.last != old.url)
        #expect(data.cookies.isEmpty)
        #expect(try await page.view.ask("document.body.innerText") as? String == "")
    }

    @Test(.timeLimit(.minutes(1))) func stuckAfterTheFirstPassGoesOn() async {
        let data = FakeData([login()])
        data.answers = 2  // reading and deleting
        #expect(await removal(data, muchTime).begin(old))
        await removal(data, noTime).finish(old)
        data.answerAll()
        data.cookies = [login("renewed")]
        #expect(await removal(data, muchTime).finishEarlier())
        #expect(data.cookies.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aFrozenPageGoesAway() async throws {
        let data = FakeData([login()])
        let page = PebblePage(defaults: defaults, data: data)
        page.trust(old)
        page.view.loadHTMLString("<p>old</p>", baseURL: old.url)
        while page.view.isLoading { try await pause() }
        let frozen = page.view
        let computing = FrozenPage(frozen)
        defer { computing.end() }
        #expect(await page.forget())
        #expect(page.view !== frozen)
        #expect(data.cookies.isEmpty)
    }

    /// WebKit does not forget a page that went, and a later one can get the same place in memory.
    @Test(.timeLimit(.minutes(1))) func everyNewPageHearsOfLogins() async throws {
        let store = WKWebsiteDataStore.default().httpCookieStore
        for turn in 1...6 {
            // A new value each time: one that is there already may be no change.
            let cookie = try #require(
                HTTPCookie(properties: [
                    .name: "other", .value: UUID().uuidString, .domain: "localhost", .path: "/",
                ]))
            let data = FakeData([])
            let page = PebblePage(defaults: defaults, data: data)
            page.trust(old)
            var changes = 0
            page.loginChanged = { changes += 1 }
            let other = Listener()
            store.add(other)
            defer { store.remove(other) }
            data.cookies = [login()]
            let start = ContinuousClock.now
            #expect(await answered("setCookie") { store.setCookie(cookie, completionHandler: $0) })
            while changes == 0, .now - start < .seconds(5) { try await pause() }
            if changes == 0 {
                // It has failed. Late, never, or only our page?
                while changes == 0, .now - start < .seconds(20) { try await pause() }
                var isThere = false
                _ = await answered("getAllCookies") { done in
                    store.getAllCookies {
                        isThere = $0.contains { $0.value == cookie.value }; done()
                    }
                }
                let verdict =
                    other.told ? "OUR PAGE WAS NOT TOLD IN TIME" : "WEBKIT TOLD NOBODY, no statement about the app"
                Issue.record(
                    """
                    \(verdict). Page \(turn) told: \(changes > 0), another listener told: \(other.told), \
                    cookie is there: \(isThere), after \((ContinuousClock.now - start) / .seconds(1)) s
                    """)
                _ = await answered("deleteCookie") { store.delete(cookie, completionHandler: $0) }
                return
            }
            _ = await answered("deleteCookie") { store.delete(cookie, completionHandler: $0) }
        }
    }

    @MainActor private final class Listener: NSObject, WKHTTPCookieStoreObserver {
        var told = false
        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { told = true }
    }

    /// The app started with a login and never saw it change.
    @Test(.timeLimit(.minutes(1))) func aLogoutIsNoticedAfterANewStart() async throws {
        let data = FakeData([login()])
        let page = PebblePage(defaults: defaults, data: data)
        page.trust(old)
        #expect(await page.login(for: old) != nil)  // the connection asks for it
        var changes = 0
        page.loginChanged = { changes += 1 }
        data.cookies = []
        page.cookiesDidChange(in: page.view.configuration.websiteDataStore.httpCookieStore)
        while changes == 0 { try await pause() }
        #expect(await page.login(for: old) == nil)
    }
}
