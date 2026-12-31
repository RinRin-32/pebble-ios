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
