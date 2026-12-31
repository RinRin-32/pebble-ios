import Foundation
import Testing
import WebKit

@testable import Pebble

/// The app's script and its messages, in a real web view with a page from memory.
@MainActor @Suite(.serialized) struct PebblePageTests {
    private static let html = """
        <body><div class="rail-scroll"></div>
        <div id="login-overlay" style="display:none"></div></body>
        """

    private func page(_ html: String = html) async throws -> PebblePage {
        let page = PebblePage()
        let address = try ServerAddress("https://pebble.example.com")
        page.trust(address)
        page.view.loadHTMLString(html, baseURL: address.url)
        while page.view.isLoading { await Task.yield() }
        return page
    }

    private func cookie() throws -> HTTPCookie {
        try #require(
            HTTPCookie(properties: [
                .name: "turnstone_auth_console", .value: "x", .domain: "localhost", .path: "/",
                .expires: Date.now + 3600,
            ]))
    }

    private func click(_ page: PebblePage) async throws {
        _ = try await page.view.evaluateJavaScript("document.getElementById('pebble-app-settings').click(); 1")
    }

    @Test(.timeLimit(.minutes(1))) func settingsButtonInPebblesMenu() async throws {
        let page = try await page()
        var opened = false
        page.openSettings = { opened = true }
        try await click(page)
        while !opened { await Task.yield() }
    }

    @Test(.timeLimit(.minutes(1))) func otherSitesCannotUseTheApp() async throws {
        let page = try await page()
        var opened = 0
        page.openSettings = { opened += 1 }
        page.trust(try ServerAddress("https://other.example.com"))
        try await click(page)
        #expect(opened == 0)
        page.trust(try ServerAddress("https://pebble.example.com"))
        try await click(page)
        // Messages arrive in order, so the first click would have been counted by now.
        while opened == 0 { await Task.yield() }
        #expect(opened == 1)
    }

    @Test(.timeLimit(.minutes(1))) func pagesCannotSeeTheAppsMessages() async throws {
        let page = try await page()
        let type = try await page.view.evaluateJavaScript("typeof (window.webkit?.messageHandlers?.pebbleApp)")
        #expect(type as? String == "undefined")
    }

    /// Cookies do not know ports, so the old login would go to the new server.
    @Test(.timeLimit(.minutes(1))) func aNewAddressDoesNotGetTheOldLogin() async throws {
        let (defaults, name) = testDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = Settings(defaults: defaults)
        let (old, new) = (try ServerAddress("http://localhost:1"), try ServerAddress("http://localhost:2"))
        settings.use(old)
        let model = AppModel(settings: settings)
        let cookie = try cookie()
        await step("test: set cookie") {
            await model.page.view.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
        }
        #expect(await step("test: login before") { await model.page.login(for: new) } != nil)
        await model.use(new)
        #expect(await step("test: login after") { await model.page.login(for: new) } == nil)
        #expect(settings.address == new)
    }

    /// The page writes its login again and again, as a renewal could at any moment.
    @Test(.timeLimit(.minutes(1))) func thePageEndsBeforeItsLoginIsRemoved() async throws {
        let page = PebblePage()
        let address = try ServerAddress("http://localhost:1")
        page.trust(address)
        let renew = "setInterval(() => (document.cookie = 'turnstone_auth_console=x; path=/'), 1)"
        page.view.loadHTMLString("<p>old</p><script>\(renew)</script>", baseURL: address.url)
        while await page.login(for: address) == nil { await Task.yield() }
        await page.forget()
        #expect(try await page.view.evaluateJavaScript("document.body.innerText") as? String == "")
        #expect(await page.login(for: address) == nil)
    }

    /// WebKit waits for every page before it says that the data is gone, also for one that hangs.
    @Test(.timeLimit(.minutes(1))) func aFrozenPageDoesNotStopALogout() async throws {
        let page = PebblePage()
        let address = try ServerAddress("http://localhost:1")
        page.trust(address)
        await page.view.configuration.websiteDataStore.httpCookieStore.setCookie(try cookie())
        page.view.loadHTMLString("<p>old</p>", baseURL: address.url)
        while page.view.isLoading { await Task.yield() }
        // It has to end: the simulator keeps the process otherwise.
        Task {
            _ = try? await page.view.evaluateJavaScript(
                "const end = Date.now() + 40000; while (Date.now() < end) {}; 1")
        }
        await Task.yield()
        let start = ContinuousClock.now
        await page.forget()
        #expect(ContinuousClock.now - start < .seconds(30))
        #expect(await page.login(for: address) == nil)
    }

    /// The app started with a login and never saw it change.
    @Test(.timeLimit(.minutes(1))) func aLogoutIsNoticedAfterANewStart() async throws {
        let cookies = WKWebsiteDataStore.default().httpCookieStore
        await cookies.setCookie(try cookie())
        let page = PebblePage()
        let address = try ServerAddress("http://localhost:1")
        page.trust(address)
        #expect(await page.login(for: address) != nil)  // the connection asks for it
        var changes = 0
        page.loginChanged = { changes += 1 }
        await cookies.deleteCookie(try cookie())
        while changes == 0 { await Task.yield() }
        #expect(await page.login(for: address) == nil)
    }

    /// Without a tap a page opens nothing, neither a window nor the browser.
    @Test(.timeLimit(.minutes(1))) func windowsNeedATap() async throws {
        let page = PebblePage()
        var opened: [URL] = []
        page.openOutside = { opened.append($0) }
        let address = try ServerAddress("https://pebble.example.com")
        page.trust(address)
        page.view.loadHTMLString(
            """
            <a id="a" target="_blank" href="https://example.com/a"></a>
            <script>window.open("https://example.com/b"); window.open("/popup"); a.click();</script>
            """, baseURL: address.url)
        while page.view.isLoading { await Task.yield() }
        // Scripts of the app count as a tap. It comes last, so the others would be there too.
        _ = try await page.view.evaluateJavaScript("window.open('https://example.com/tap'); 1")
        while !opened.contains(where: { $0.path() == "/tap" }) { await Task.yield() }
        #expect(opened.map { $0.path() } == ["/tap"])
        #expect(page.popup == nil)
    }

    /// The check holds back the page's dialogs, so it is only for sign-in pages of other sites.
    @Test(.timeLimit(.minutes(1))) func fraudIsCheckedWhileSigningIn() async throws {
        let page = PebblePage()
        let address = try ServerAddress("http://localhost:1")
        let preferences = page.view.configuration.preferences
        page.load(address)
        #expect(!preferences.isFraudulentWebsiteWarningEnabled)
        page.view.load(URLRequest(url: address.url.appending(path: "v1/api/auth/oidc/authorize")))
        while !preferences.isFraudulentWebsiteWarningEnabled { await Task.yield() }
        page.view.load(URLRequest(url: address.url))
        while preferences.isFraudulentWebsiteWarningEnabled { await Task.yield() }
    }

    @Test func requestsAreNotRedirected() async {
        let url = URL(string: "https://pebble.example.com")!
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let task = URLSession.shared.dataTask(with: url)
        let next = await NoRedirects().urlSession(
            .shared, task: task, willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: URL(string: "https://evil.example.com")!))
        #expect(next == nil)
    }
}
