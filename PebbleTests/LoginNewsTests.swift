import Foundation
import Testing
import WebKit

@testable import Pebble

/// Only for the measuring run: when does WebKit tell of a changed cookie, if at all?
@MainActor @Suite(.serialized) final class LoginNewsTests {
    @MainActor private final class Watcher: NSObject, WKHTTPCookieStoreObserver {
        var told = 0
        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { told += 1 }
    }
    private let store = WKWebsiteDataStore.default().httpCookieStore
    private let (defaults, name) = testDefaults()
    private let pebble = try! ServerAddress("http://localhost:8765")

    isolated deinit { UserDefaults.standard.removePersistentDomain(forName: name) }

    private func say(_ text: String) { FileHandle.standardError.write(Data("\nLOGINS \(text)\n".utf8)) }

    /// How long until it is so, up to 40 s.
    private func time(_ isSo: @escaping @MainActor () async -> Bool) async -> String {
        let start = ContinuousClock.now
        while .now - start < .seconds(40) {
            if await isSo() { return "after \((ContinuousClock.now - start) / .milliseconds(1)) ms" }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return "not in 40 s"
    }

    private func cookie(_ name: String) -> HTTPCookie {
        HTTPCookie(properties: [
            .name: name, .value: UUID().uuidString, .domain: "localhost", .path: "/", .expires: Date.now + 3600,
        ])!
    }

    /// As in `everyNewPageHearsOfLogins`, with a longer wait and another listener next to it.
    @Test(.timeLimit(.minutes(6))) func setByTheApp() async {
        for turn in 1...3 {
            let data = FakeData()
            let page = PebblePage(defaults: defaults, data: data)
            page.trust(pebble)
            var changes = 0
            page.loginChanged = { changes += 1 }
            let watcher = Watcher()
            store.add(watcher)
            data.cookies = [cookie(ServerAddress.loginName)]
            let other = cookie("other")
            await store.setCookie(other)
            async let page1 = time { changes > 0 }
            async let listener = time { watcher.told > 0 }
            async let there = time { await self.store.allCookies().contains { $0.name == "other" } }
            await say("set by the app, \(turn): page told \(page1), listener told \(listener), in the store \(there)")
            store.remove(watcher)
            await store.deleteCookie(other)
        }
    }

    /// As in the app: pebble's page logs in, and the server sets the cookie.
    @Test(.timeLimit(.minutes(6))) func setByTheServer() async throws {
        for turn in 1...3 {
            let page = PebblePage(defaults: defaults)
            page.trust(pebble)
            var changes = 0
            page.loginChanged = { changes += 1 }
            let watcher = Watcher()
            store.add(watcher)
            page.view.load(URLRequest(url: pebble.url))
            let loaded = await time { !page.view.isLoading && page.view.url != nil }
            changes = 0
            watcher.told = 0
            let status = try? await page.view.callAsyncJavaScript(
                "return (await fetch('/v1/api/auth/login', { method: 'POST' })).status", contentWorld: .page)
            async let page1 = time { changes > 0 }
            async let listener = time { watcher.told > 0 }
            async let there = time { await self.store.allCookies().contains { $0.name == ServerAddress.loginName } }
            await say(
                "set by the server, \(turn): loaded \(loaded), answer \(status as? Int ?? 0), page told \(page1), "
                    + "listener told \(listener), in the store \(there)")
            store.remove(watcher)
            for old in await store.allCookies() where old.name == ServerAddress.loginName {
                await store.deleteCookie(old)
            }
        }
    }
}
