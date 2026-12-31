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

    /// Also in new windows, which get their settings from the page that opened them.
    @Test(.timeLimit(.minutes(1))) func feelsLikeAnApp() async throws {
        let html = """
            <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=5">
            <p>text</p><button>button</button>
            """
        let page = try await page(html)
        page.view.frame = CGRect(x: 0, y: 0, width: 300, height: 600)
        _ = try await page.view.evaluateJavaScript("window.open('/popup'); 1")
        while page.popup == nil { await Task.yield() }
        let popup = try #require(page.popup).view
        popup.stopLoading()
        popup.frame = page.view.frame
        popup.loadHTMLString(html, baseURL: URL(string: "https://pebble.example.com"))
        for view in [page.view, popup] {
            while view.isLoading || view.scrollView.maximumZoomScale != 1 { await Task.yield() }
            #expect(view.scrollView.minimumZoomScale == 1)
            let styles = try await view.evaluateJavaScript(
                """
                const of = (name) => getComputedStyle(document.querySelector(name));
                [of("p").webkitUserSelect, of("button").webkitUserSelect,
                 of("button").webkitTapHighlightColor].join(" / ")
                """)
            #expect(styles as? String == "text / none / rgba(0, 0, 0, 0)")
        }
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

    @Test(.timeLimit(.minutes(1))) func aClosedWindowEndsItsSignIn() async throws {
        let page = PebblePage()
        page.trust(try ServerAddress("http://localhost:59999"))
        let preferences = page.view.configuration.preferences
        page.view.loadHTMLString("<p>pebble</p>", baseURL: URL(string: "http://localhost:59999"))
        while page.view.isLoading { await Task.yield() }
        _ = try await page.view.evaluateJavaScript("window.open('http://localhost:59999/v1/api/mcp/oauth/start'); 1")
        while !preferences.isFraudulentWebsiteWarningEnabled { await Task.yield() }
        #expect(page.popup != nil)
        page.popup = nil
        #expect(!preferences.isFraudulentWebsiteWarningEnabled)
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
