import Foundation
import Testing

@testable import Pebble

@Suite struct ServerAddressTests {
    @Test(arguments: [
        ("my-server.example.ts.net", "https://my-server.example.ts.net/"),
        (" https://Pebble.example.com/some/page?x=1 ", "https://pebble.example.com/"),
        ("https://pebble.example.com:8443", "https://pebble.example.com:8443/"),
        ("http://localhost:8765", "http://localhost:8765/"),
    ])
    func accepts(text: String, url: String) throws {
        #expect(try ServerAddress(text).url.absoluteString == url)
    }

    @Test(arguments: [
        ("", ServerAddress.Problem.empty), ("http://pebble.example.com", .notHTTPS),
        ("http://localhost.example.com", .notHTTPS), ("http://127.0.0.1", .notHTTPS),
        ("https://user:secret@example.com", .invalid), ("ftp://example.com", .invalid), ("https://", .invalid),
    ])
    func refuses(text: String, problem: ServerAddress.Problem) {
        #expect(throws: problem) { try ServerAddress(text) }
    }

    @Test func knowsItsOrigin() throws {
        let address = try ServerAddress("https://pebble.example.com")
        #expect(address.contains(URL(string: "https://pebble.example.com:443/chat")))
        #expect(address.contains(scheme: "https", host: "pebble.example.com", port: 0))
        for other in [
            "http://pebble.example.com/", "https://pebble.example.com:8443/", "https://example.com/",
            "https://pebble.example.com.evil.com/", "https://pebble.example.com@evil.com/",
        ] {
            #expect(!address.contains(URL(string: other)), "\(other)")
        }
        #expect(!address.contains(nil))
        #expect(address.deviceSocket.absoluteString == "wss://pebble.example.com/v1/api/devices/connect")
    }

    @Test func onlyItsOwnLoginCookie() throws {
        let address = try ServerAddress("https://pebble.example.com")
        func cookie(_ name: String, _ domain: String, expires: Date? = nil) -> HTTPCookie {
            var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: "x", .domain: domain, .path: "/"]
            properties[.expires] = expires
            return HTTPCookie(properties: properties)!
        }
        #expect(address.isLogin(cookie("turnstone_auth_console", "pebble.example.com")))
        #expect(!address.isLogin(cookie("other", "pebble.example.com")))
        #expect(!address.isLogin(cookie("turnstone_auth_console", ".example.com")))
        #expect(!address.isLogin(cookie("turnstone_auth_console", "evil.com")))
        #expect(!address.isLogin(cookie("turnstone_auth_console", "pebble.example.com", expires: .now - 10)))
    }
}

@Suite struct ConnectionCheckTests {
    private func check(_ code: URLError.Code, _ address: String, tailscaleOn: Bool) throws -> ConnectionCheck {
        ConnectionCheck(URLError(code), address: try ServerAddress(address), tailscaleOn: tailscaleOn)
    }

    @Test func tellsWhatIsWrong() throws {
        let (tail, web) = ("https://box.example.ts.net", "https://pebble.example.com")
        #expect(try check(.cannotFindHost, tail, tailscaleOn: false) == .tailscaleOff)
        #expect(try check(.timedOut, tail, tailscaleOn: false) == .tailscaleOff)
        #expect(try check(.cannotFindHost, tail, tailscaleOn: true) == .unknownName)
        #expect(try check(.timedOut, tail, tailscaleOn: true) == .noAnswer)
        #expect(try check(.cannotFindHost, web, tailscaleOn: false) == .unknownName)
        #expect(try check(.cannotConnectToHost, web, tailscaleOn: false) == .noAnswer)
        #expect(try check(.notConnectedToInternet, tail, tailscaleOn: false) == .offline)
        #expect(try check(.serverCertificateUntrusted, tail, tailscaleOn: false) == .badCertificate)
    }

    @Test func recognisesPebble() {
        let health = Data(#"{"status":"ok","service":"pebble-console","nodes":1}"#.utf8)
        #expect(ConnectionCheck(status: 200, body: health) == .pebble)
        #expect(ConnectionCheck(status: 302, body: health) == .notPebble)
        #expect(ConnectionCheck(status: 200, body: Data("<html>".utf8)) == .notPebble)
        #expect(ConnectionCheck(status: 200, body: Data(#"{"service":"other"}"#.utf8)) == .notPebble)
        #expect(ConnectionCheck(status: 502, body: Data()) == .serverDown)
    }

    @Test func tailscaleAddresses() {
        #expect(Tailscale.isAddress("100.64.0.1") && Tailscale.isAddress("100.127.255.254"))
        for other in ["100.63.0.1", "100.128.0.1", "10.0.0.1", "100.64.0", "100.64.0.300", "a.b.c.d"] {
            #expect(!Tailscale.isAddress(other), "\(other)")
        }
    }
}

@Suite struct NavigationRulesTests {
    @Test func staysOnPebble() throws {
        var rules = NavigationRules(address: try ServerAddress("https://pebble.example.com"))
        func decide(_ url: String, in frame: NavigationRules.Frame = .main, clicked: Bool = true)
            -> NavigationRules.Decision
        {
            rules.decide(URL(string: url), in: frame, clicked: clicked)
        }
        #expect(decide("https://pebble.example.com/coordinator/1") == .allow)
        #expect(decide("https://example.com/") == .openOutside)
        #expect(decide("https://example.com/", clicked: false) == .cancel)
        #expect(decide("https://example.com/frame", in: .inner, clicked: false) == .allow)
        #expect(decide("blob:https://pebble.example.com/1") == .allow)
        #expect(decide("blob:https://example.com/1") == .cancel)
        #expect(decide("mailto:a@example.com") == .openOutside)
        #expect(decide("mailto:a@example.com", clicked: false) == .cancel)
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "shortcuts://run", "data:text/html,x"] {
            #expect(decide(bad) == .cancel, "\(bad)")
        }
    }

    @Test func loginElsewhereComesBack() throws {
        var rules = NavigationRules(address: try ServerAddress("https://pebble.example.com"))
        func decide(_ url: String, in frame: NavigationRules.Frame = .main) -> NavigationRules.Decision {
            rules.decide(URL(string: url), in: frame, clicked: false)
        }
        #expect(decide("https://pebble.example.com/v1/api/auth/oidc/authorize") == .allow)
        #expect(decide("https://login.example.org/form") == .allow)
        #expect(decide("http://login.example.org/form") == .cancel)
        // The fraud check has begun by then, so once more without it, but only once.
        #expect(decide("https://pebble.example.com/v1/api/auth/oidc/callback?code=1") == .loadAgain)
        #expect(decide("https://pebble.example.com/v1/api/auth/oidc/callback?code=1") == .allow)
        // The login is over, and nobody clicked.
        #expect(decide("https://login.example.org/form") == .cancel)
        // A form cannot be sent twice.
        #expect(decide("https://pebble.example.com/v1/api/auth/oidc/authorize") == .allow)
        let back = URL(string: "https://pebble.example.com/v1/api/auth/oidc/callback")
        #expect(rules.decide(back, in: .main, clicked: false, isGet: false) == .allow)
    }
}

@MainActor @Suite struct SettingsTests {
    @Test func startsClosedAndRemembers() throws {
        let (defaults, name) = testDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = Settings(defaults: defaults)
        #expect(settings.address == nil)
        #expect(settings.access == Access() && !settings.shortcuts)
        #expect(!settings.access.hasEntries && !settings.access.location && !settings.access.changes)

        settings.use(try ServerAddress("https://one.example.com"))
        settings.access.calendar = true
        settings.access.calendarIDs = ["a"]
        settings.access.location = true
        settings.access.exactLocation = true
        settings.shortcuts = true
        settings.sharing = true
        let again = Settings(defaults: defaults)
        #expect(again.address == settings.address)
        #expect(again.access == settings.access)
        #expect(again.shortcuts && again.sharing)
        #expect(again.deviceID == settings.deviceID)
    }

    @Test func anotherServerStartsClosed() throws {
        let (defaults, name) = testDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = Settings(defaults: defaults)
        settings.use(try ServerAddress("https://one.example.com"))
        settings.sharing = true
        settings.shortcuts = true
        settings.access = Access(calendar: true, reminders: true, changes: true, calendarIDs: ["a"], listIDs: ["b"])
        settings.use(try ServerAddress("https://one.example.com/"))
        #expect(settings.access.calendar)
        settings.use(try ServerAddress("https://two.example.com"))
        #expect(!settings.shortcuts && !settings.sharing)
        #expect(settings.access == Access())
    }
}

/// Settings of their own for one test. Remove them by name afterwards.
func testDefaults() -> (UserDefaults, name: String) {
    let name = "test-\(UUID().uuidString)"
    return (UserDefaults(suiteName: name)!, name)
}

/// Between two looks at something a test waits for. `Task.yield()` would keep the main thread busy,
/// which WebKit needs for its answers, and would go on after the test's time is up. This throws then.
func pause() async throws { try await Task.sleep(for: .milliseconds(15)) }

/// A new window that starts a login does not open the main page to other sites.
@Test func signingInStaysInItsWindow() throws {
    var rules = NavigationRules(address: try ServerAddress("https://pebble.example.com"))
    let login = URL(string: "https://pebble.example.com/v1/api/mcp/oauth/start")
    #expect(rules.decide(login, in: .newWindow, clicked: true) == .allow)
    #expect(!rules.isSigningIn)
    #expect(rules.decide(URL(string: "https://example.com/"), in: .main, clicked: false) == .cancel)
}
