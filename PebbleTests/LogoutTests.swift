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
    var isAsked: Bool { !waiting.isEmpty }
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

    /// Nothing of this waits for a task: in CI on iOS 27 none went on for minutes.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func leavingClosesEverythingAtOnce(newAddress: Bool) async throws {
        _ = await AppModel.main.page.login(for: old)
        let data = FakeData([login()])
        // An earlier logout, and WebKit does not answer: this start is stuck.
        #expect(await removal(data, muchTime).begin(old))
        data.answers = 0
        let model = model(data, muchTime)
        SharedLogin(address: "http://localhost:1/", cookie: "old").save()
        let work = newAddress ? model.startLeaving(for: new) : model.startLeaving()
        // No `await` since then.
        #expect(model.isLeaving)
        #expect(SharedLogin.read() == nil)
        #expect(model.device.state == .off)
        #expect(removal(data, muchTime).isPending)
        data.answerAll()
        await work?.value
        #expect(!model.isLeaving && model.settings.address == (newAddress ? new : old))
        #expect(model.startLeaving(for: model.settings.address!) == nil, "the same address is no leaving")
    }

    /// As above, without an earlier logout.
    @Test(.timeLimit(.minutes(1))) func theRemovalIsNotedAtOnce() async throws {
        let data = FakeData([login()])
        let model = model(data, muchTime)
        #expect(!removal(data, muchTime).isPending)
        let work = model.startLeaving()
        #expect(removal(data, muchTime).isPending)
        #expect(await model.page.login(for: old) == nil)
        await work?.value
        #expect(data.cookies.isEmpty)
    }

    /// A logout begins while the start still finishes an earlier one. In between nobody gets the login,
    /// and if the app is closed there, the next start goes on with it.
    @Test(.timeLimit(.minutes(1)), arguments: ["http://localhost:1", "https://pebble.example.com"])
    func aLogoutDuringAStuckStartStaysNoted(earlier: String) async throws {
        let data = FakeData([login()])
        #expect(await removal(data, muchTime).begin(try ServerAddress(earlier)))
        data.answers = 0
        let page = PebblePage(defaults: defaults, data: data, limit: muchTime)
        page.trust(old)
        let start = Task { await page.finishLogout() }
        while !data.isAsked { try await pause() }
        page.startForgetting()
        data.cookies = []
        data.answerAll()
        #expect(await start.value)
        // It came back just now.
        data.cookies = [login("newer")]
        #expect(await page.login(for: old) == nil)
        #expect(await removal(data, muchTime).finishEarlier())
        #expect(data.cookies.isEmpty)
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

    /// WebKit does not say which cookies there are: for now there is no login, and nothing waits for
    /// it. If it answers after all, the connection and the share sheet hear of the login.
    @Test(.timeLimit(.minutes(1))) func withoutAnAnswerThereIsNoLogin() async throws {
        let data = FakeData([login()])
        let settings = Settings(defaults: defaults)
        settings.use(old)
        settings.shortcuts = true
        let model = AppModel(settings: settings, data: data, limit: noTime)
        model.page.trust(old)
        data.answers = 0
        var ends: [String] = []
        let work = [
            Task { ends.append(await model.page.login(for: old) ?? "no login") },
            Task { do { _ = try await model.ask("Hello") } catch { ends.append("\(error)") } },
        ]
        func wait(while waits: () -> Bool) async throws {
            let end = ContinuousClock.now + .seconds(5)
            while waits(), .now < end { try await pause() }
        }
        try await wait { ends.count < 2 }
        #expect(Set(ends) == ["no login", "\(AskProblem.loggedOut)"])
        var changes = 0
        model.page.loginChanged = { changes += 1 }
        data.answerAll()
        for task in work { await task.value }
        try await wait { changes == 0 }
        #expect(changes == 1 && model.page.hasLogin)
    }

    /// A page that knows its login, and a limit that is over when the test says so.
    @MainActor private final class Slow {
        final class Time { var isOver = false }
        let data: FakeData
        let page: PebblePage
        let time = Time()
        var (changes, finds, questions) = (0, 0, 0)

        init(_ cookie: HTTPCookie, _ address: ServerAddress, _ defaults: UserDefaults) {
            data = FakeData([cookie])
            let limit = Limit { [time] _, action in if time.isOver { Task { action() } } }
            page = PebblePage(defaults: defaults, data: data, limit: limit)
            page.trust(address)
            page.loginChanged = { [weak self] in self?.changes += 1 }
            page.loginFound = { [weak self] in self?.finds += 1 }
            data.asked = { [weak self] in self?.questions += 1 }
        }

        func cookiesChange() { page.cookiesDidChange(in: page.view.configuration.websiteDataStore.httpCookieStore) }
        /// WebKit says nothing any more, and every limit is over at once.
        func getStuck() { (data.answers, time.isOver) = (0, true) }
        func settle() async throws { for _ in 0..<10 { try await pause() } }
    }

    @Test(.timeLimit(.minutes(1))) func aSlowAnswerIsNoLogout() async throws {
        let slow = Slow(login(), old, defaults)
        let known = await slow.page.login(for: old)
        slow.getStuck()
        slow.cookiesChange()
        try await slow.settle()
        #expect(slow.questions == 2 && slow.changes == 0 && slow.page.hasLogin)
        slow.data.answerAll()
        try await slow.settle()
        // Nobody missed it, and nothing is new.
        #expect(slow.changes == 0 && slow.finds == 0)
        #expect(await slow.page.login(for: old) == known)
    }

    @Test(.timeLimit(.minutes(1))) func whoGotNoAnswerHearsOfItOnce() async throws {
        let slow = Slow(login(), old, defaults)
        #expect(await slow.page.login(for: old) != nil)
        slow.getStuck()
        for _ in 1...3 { #expect(await slow.page.login(for: old) == nil) }
        #expect(slow.page.hasLogin)
        slow.data.answerAll()
        try await slow.settle()
        // The same login: what is connected with it may stay.
        #expect(slow.finds == 1 && slow.changes == 0)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aLogoutAfterAnUnansweredReadingIsNoticedOnce(answersLate: Bool) async throws {
        let slow = Slow(login(), old, defaults)
        #expect(await slow.page.login(for: old) != nil)
        slow.getStuck()
        #expect(await slow.page.login(for: old) == nil)
        slow.data.cookies = []
        if answersLate { slow.data.answerAll() }
        (slow.data.answers, slow.time.isOver) = (.max, false)
        slow.cookiesChange()
        try await slow.settle()
        #expect(slow.changes == 1 && slow.finds == 0 && !slow.page.hasLogin)
    }

    /// Always answers, but always too late. Who hears of the login asks for it again, as the app does.
    @Test(.timeLimit(.minutes(1))) func alwaysLateIsNoEndlessChain() async throws {
        let slow = Slow(login(), old, defaults)
        slow.getStuck()
        for _ in 1...3 { #expect(await slow.page.login(for: old) == nil) }
        var found: [String] = []
        let again = { [unowned slow] in
            _ = Task { if let login = await slow.page.login(for: old) { found.append(login) } }
        }
        (slow.page.loginChanged, slow.page.loginFound) = (again, again)
        for _ in 0..<20 {
            if slow.data.isAsked { slow.data.answerFirst() }
            try await slow.settle()
        }
        #expect(found.count == 1 && slow.questions == 3)
    }

    /// What came late is used for a while. A newer answer counts more.
    @Test(.timeLimit(.minutes(1))) func aLogoutAfterALateLoginCounts() async throws {
        let slow = Slow(login(), old, defaults)
        slow.getStuck()
        #expect(await slow.page.login(for: old) == nil)
        slow.data.answerAll()
        try await slow.settle()
        #expect(slow.page.hasLogin)
        (slow.data.cookies, slow.time.isOver, slow.changes) = ([], false, 0)
        slow.page.lookForLogin()
        try await slow.settle()
        #expect(slow.changes == 1)
        #expect(await slow.page.login(for: old) == nil)
    }

    @Test(.timeLimit(.minutes(1))) func lookingGoesOnWhileOneAnswerIsMissing() async throws {
        let slow = Slow(login(), old, defaults)
        #expect(await slow.page.login(for: old) != nil)
        slow.getStuck()
        slow.page.lookForLogin()
        try await slow.settle()
        #expect(slow.data.isAsked && slow.changes == 0)
        (slow.data.answers, slow.time.isOver, slow.data.cookies) = (.max, false, [])
        slow.page.lookForLogin()
        try await slow.settle()
        #expect(slow.changes == 1 && !slow.page.hasLogin)
    }

    /// WebKit answers nothing for a long time.
    @Test(.timeLimit(.minutes(1))) func lookingDoesNotPileUpQuestions() async throws {
        let slow = Slow(login(), old, defaults)
        #expect(await slow.page.login(for: old) != nil)
        slow.getStuck()
        for _ in 1...6 {
            slow.page.lookForLogin()
            try await slow.settle()
        }
        #expect(slow.questions == 3)
        (slow.time.isOver, slow.data.cookies) = (false, [])
        slow.data.answerAll()
        try await slow.settle()
        slow.page.lookForLogin()
        try await slow.settle()
        #expect(slow.questions == 4 && !slow.page.hasLogin)
    }

    enum Leaving: CaseIterable { case logout, newAddress }

    @Test(.timeLimit(.minutes(1)), arguments: Leaving.allCases)
    func aLateAnswerIsNotUsedAfterLeaving(_ leaving: Leaving) async throws {
        let slow = Slow(login(), old, defaults)
        slow.getStuck()
        #expect(await slow.page.login(for: old) == nil)
        // Only the old question stays open.
        (slow.data.answers, slow.time.isOver) = (.max, false)
        switch leaving {
        case .logout: #expect(await slow.page.forget())
        case .newAddress: slow.page.trust(new)
        }
        try await slow.settle()
        slow.changes = 0
        let asked = slow.questions
        // As if WebKit had looked before.
        slow.data.cookies = [login()]
        slow.data.answerFirst()
        try await slow.settle()
        #expect(slow.changes == 0 && slow.finds == 0 && !slow.page.hasLogin && slow.questions == asked)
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
