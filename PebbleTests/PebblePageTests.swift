import Foundation
import Testing
import WebKit

@testable import Pebble

/// The app's script and its messages, in a real web view with a page from memory.
@MainActor @Suite(.serialized) struct PebblePageTests {
    /// With pebble's real settings page, see tools/pebble/README.md.
    private static let html: String = {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../tools/pebble")
        func file(_ name: String) -> String {
            try! String(contentsOf: folder.appending(path: name).standardized, encoding: .utf8)
        }
        return """
            <!doctype html><meta name="viewport" content="width=device-width">
            <style>\(file("settings.css"))</style>
            <body><div id="login-overlay" style="display:none"></div>
            <script type="module">\(file("settings_frame.js"))
            const page = (id) => ({ id, label: id, lead: "", icon: "M4 7h16", render() {} });
            const pages = ["general", "devices"].map(page);
            const content = {
              groups: () => [{ title: "", pages }, { title: "Admin", pages: [page("people")] }],
              find: (id) => pages.find((p) => p.id === id),
            };
            window.frame = new SettingsFrame(content, { dock: document.createElement("div"), signOut() {} });
            </script></body>
            """
    }()

    private func page(_ html: String = html) async throws -> PebblePage {
        let page = PebblePage()
        let address = try ServerAddress("https://pebble.example.com")
        page.trust(address)
        page.view.loadHTMLString(html, baseURL: address.url)
        try await loaded(page.view)
        return page
    }

    /// Until the page itself is there. `isLoading` alone can be over before that.
    private func loaded(_ view: WKWebView, isBlank: Bool = false) async throws {
        let isThere = "\(isBlank) || location.protocol !== 'about:' && document.readyState === 'complete'"
        while view.isLoading { try await pause() }
        while try await answer(of: view, { try await view.evaluateJavaScript(isThere) as? Bool }) != true {
            try await pause()
        }
    }

    /// The app's script adds the button after the page has loaded.
    private func pageWithButton(_ html: String = html) async throws -> PebblePage {
        let page = try await page(html)
        try await untilButton(page)
        return page
    }

    private func untilButton(_ page: PebblePage) async throws {
        while try await run(page, "document.getElementById('pebble-app-settings')?.id") == nil { try await pause() }
    }

    private func run(_ page: PebblePage, _ script: String) async throws -> String? {
        try await answer(of: page.view) { try await page.view.evaluateJavaScript(script) as? String }
    }

    private func click(_ page: PebblePage) async throws {
        _ = try await page.view.evaluateJavaScript("document.getElementById('pebble-app-settings').click(); 1")
    }

    /// Each page kept would keep its web process too.
    @Test(.timeLimit(.minutes(1))) func aPageGoesWithItsLastUser() async throws {
        let (defaults, name) = testDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        weak var page: PebblePage?
        weak var view: WKWebView?
        do {
            let model = AppModel(settings: Settings(defaults: defaults))
            model.page.view.loadHTMLString("<p>pebble</p>", baseURL: nil)
            try await loaded(model.page.view, isBlank: true)
            (page, view) = (model.page, model.page.view)
        }
        let end = ContinuousClock.now + .seconds(20)
        while page != nil || view != nil, .now < end { try await pause() }
        #expect(page == nil && view == nil)
    }

    /// Two uses shortly after each other have the same text.
    @Test func aSecondNoticeStaysItsWholeTime() async throws {
        let (defaults, name) = testDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var ends: [CheckedContinuation<Void, Never>] = []
        let phone = Phone(noticeTime: { await withCheckedContinuation { ends.append($0) } })
        let model = AppModel(settings: Settings(defaults: defaults), phone: phone)
        model.show("pebble asked where you are")
        model.show("pebble asked where you are")
        while ends.count < 2 { try await pause() }
        ends[0].resume()
        for _ in 0..<20 { await Task.yield() }
        #expect(model.notice != nil)
        ends[1].resume()
        while model.notice != nil { try await pause() }
    }

    @Test(.timeLimit(.minutes(1))) func settingsButtonInPebblesMenu() async throws {
        let page = try await pageWithButton()
        var opened = false
        page.openSettings = { opened = true }
        try await click(page)
        while !opened { try await pause() }
    }

    /// Whenever the list can be seen, "App settings" is in it, once and with the person's own pages.
    @Test(.timeLimit(.minutes(1))) func settingsButtonCanBeSeen() async throws {
        let page = try await pageWithButton()
        page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        while try await run(page, "String(innerWidth)") != "390" { try await pause() }
        let seen = """
            (() => {
              const found = document.querySelectorAll("#pebble-app-settings");
              const box = found[0]?.parentElement;
              return [found.length, found[0]?.checkVisibility(), found[0]?.offsetHeight >= 44,
                box === document.querySelector(".set-box")].join();
            })()
            """
        // The list, a page, the list again.
        for step in ["frame.open()", "frame.show('', 1)"] {
            _ = try await run(page, "\(step); ''")
            #expect(try await run(page, seen) == "1,true,true,true", "\(step)")
            _ = try await run(page, "frame.show('devices', 2); ''")
            #expect(try await run(page, seen) == "1,false,false,true", "a page covers the list")
        }
    }

    /// On a slow phone pebble's own scripts can come long after the page.
    @Test(.timeLimit(.minutes(1))) func settingsButtonComesWithALateList() async throws {
        let late = Self.html.replacing("window.frame = new", with: "window.begin = () => window.frame = new")
        let page = try await page(late)
        while page.hasMenu { try await pause() }
        _ = try await run(page, "begin(); ''")
        try await untilButton(page)
        while !page.hasMenu { try await pause() }
        _ = try await run(page, "frame.open(); ''")
        #expect(try await run(page, "String(document.querySelectorAll('.set-box #pebble-app-settings').length)") == "1")
    }

    /// A pebble whose settings look different: then the app shows its own button.
    @Test(
        .timeLimit(.minutes(1)), arguments: ["<div class='rail-scroll'></div>", "<dialog class='settings'></dialog>"])
    func withoutPebblesSettingsTheAppHasAButton(html: String) async throws {
        let page = try await page("<body>\(html)</body>")
        while page.hasMenu { try await pause() }
    }

    @Test(.timeLimit(.minutes(1))) func otherSitesCannotUseTheApp() async throws {
        let page = try await pageWithButton()
        var opened = 0
        page.openSettings = { opened += 1 }
        page.trust(try ServerAddress("https://other.example.com"))
        try await click(page)
        #expect(opened == 0)
        page.trust(try ServerAddress("https://pebble.example.com"))
        try await click(page)
        // Messages arrive in order, so the first click would have been counted by now.
        while opened == 0 { try await pause() }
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
        while page.popup == nil { try await pause() }
        let popup = try #require(page.popup).view
        popup.stopLoading()
        popup.frame = page.view.frame
        popup.loadHTMLString(html, baseURL: URL(string: "https://pebble.example.com"))
        for view in [page.view, popup] {
            try await loaded(view)
            while view.scrollView.maximumZoomScale != 1 { try await pause() }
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
        try await loaded(page.view)
        // Scripts of the app count as a tap. It comes last, so the others would be there too.
        _ = try await page.view.evaluateJavaScript("window.open('https://example.com/tap'); 1")
        while !opened.contains(where: { $0.path() == "/tap" }) { try await pause() }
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
        while !preferences.isFraudulentWebsiteWarningEnabled { try await pause() }
        page.view.load(URLRequest(url: address.url))
        while preferences.isFraudulentWebsiteWarningEnabled { try await pause() }
    }

    @Test(.timeLimit(.minutes(1))) func aClosedWindowEndsItsSignIn() async throws {
        let page = PebblePage()
        page.trust(try ServerAddress("http://localhost:59999"))
        let preferences = page.view.configuration.preferences
        page.view.loadHTMLString("<p>pebble</p>", baseURL: URL(string: "http://localhost:59999"))
        try await loaded(page.view)
        _ = try await page.view.evaluateJavaScript("window.open('http://localhost:59999/v1/api/mcp/oauth/start'); 1")
        while !preferences.isFraudulentWebsiteWarningEnabled { try await pause() }
        #expect(page.popup != nil)
        page.popup = nil
        #expect(!preferences.isFraudulentWebsiteWarningEnabled)
    }

    /// pebble's own page, as far as the shortcuts use it.
    private static let shell = """
        <body><div id="login-overlay" style="display:none"></div>
        <div id="home-coord-composer-mount"><button class="composer-voice-btn" hidden></button></div>
        <script>
          window.did = [];
          document.querySelector(".composer-voice-btn").onclick = () => did.push("voice");
          window.start = () => {
            window.TS_APP = { newChat: () => did.push("new") };
            window.TS_SHELL = { panes: { openPane: (kind, id, at) => did.push([kind, id, at.nodeId].join()) } };
          };
        </script></body>
        """

    private func did(_ page: PebblePage) async throws -> String? {
        try await run(page, "did.join(' ')")
    }

    @Test(.timeLimit(.minutes(1))) func shortcutsWaitForPebble() async throws {
        let page = try await page(Self.shell)
        page.perform(.open(Chat(id: "c'1", node: "n")))
        #expect(try await did(page) == "")
        _ = try await page.view.evaluateJavaScript("start(); 1")
        while try await did(page) == "" { try await pause() }
        #expect(try await did(page) == "interactive,c'1,n")
    }

    @Test(.timeLimit(.minutes(1))) func voiceModeStartsOnceWhenItIsThere() async throws {
        let page = try await page(Self.shell)
        page.perform(.voice)
        page.perform(.voice)
        _ = try await page.view.evaluateJavaScript("start(); 1")
        while try await did(page) == "" { try await pause() }
        _ = try await page.view.evaluateJavaScript("document.querySelector('.composer-voice-btn').hidden = false; 1")
        while try await did(page) == "new" { try await pause() }
        #expect(try await did(page) == "new voice")
    }

    /// Also when voice mode already waits in the page.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aNewerActionReplacesVoiceMode(waits: Bool) async throws {
        let page = try await page(Self.shell)
        page.perform(.voice)
        while waits, try await page.view.evaluateJavaScript("window.pebbleAppAction ?? 0") as? Int != 1 {
            try await pause()
        }
        page.perform(.open(Chat(id: "c", node: "n")))
        _ = try await page.view.evaluateJavaScript(
            "document.querySelector('.composer-voice-btn').hidden = false; start(); 1")
        while try await did(page) == "" { try await pause() }
        #expect(try await did(page) == "interactive,c,n")
    }

    /// Asleep too long, or logged out while it waits for the button.
    @Test(.timeLimit(.minutes(1)), arguments: [(0, ""), (60_000, "new")])
    func voiceModeDoesNotStartLate(milliseconds: Int, before: String) async throws {
        let steps = Steps("voiceModeDoesNotStartLate(\(milliseconds))")
        steps.now = "loading the page"
        let page = try await page(Self.shell)
        steps.now = "preparing the page"
        _ = try await run(
            page,
            """
            start();
            TS_APP.newChat = () => {
              did.push("new");
              document.getElementById("login-overlay").style.display = "";
              document.querySelector(".composer-voice-btn").hidden = false;
            };
            ""
            """)
        steps.now = "the action"
        let done = try await answer(of: page.view) {
            try await page.view.callAsyncJavaScript(
                PebblePage.actionScript,
                arguments: ["action": "voice", "id": "", "node": "", "number": 1, "milliseconds": milliseconds],
                contentWorld: .page) as? Bool
        }
        steps.now = "reading what it did"
        #expect(done == false)
        #expect(try await did(page) == before)
    }

    @Test(.timeLimit(.minutes(1))) func shortcutsNeedTheirSwitchAndALogin() async throws {
        let (defaults, name) = testDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = Settings(defaults: defaults)
        let model = AppModel(settings: settings, data: FakeData())
        func problem() async -> AskProblem? {
            do { _ = try await model.ask("x") } catch { return error as? AskProblem }
            return nil
        }
        #expect(await problem() == .switchedOff)
        #expect(throws: AskProblem.switchedOff) { try model.openFromShortcut(.voice) }
        settings.shortcuts = true
        #expect(await problem() == .noAddress)
        settings.use(try ServerAddress("https://nobody.example.com"))
        #expect(await problem() == .loggedOut)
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
