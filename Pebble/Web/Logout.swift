import CryptoKit
import Foundation
import WebKit
import os

/// What pebble's pages stored on the phone. WebKit answers late or never when it is stuck.
@MainActor protocol WebData {
    func allCookies() async -> [HTTPCookie]
    func deleteCookie(_ cookie: HTTPCookie) async
    func removeAll() async
}

struct WebKitData: WebData {
    private let store = WKWebsiteDataStore.default()

    func allCookies() async -> [HTTPCookie] { await store.httpCookieStore.allCookies() }
    func deleteCookie(_ cookie: HTTPCookie) async { await store.httpCookieStore.deleteCookie(cookie) }
    func removeAll() async {
        var types = WKWebsiteDataStore.allWebsiteDataTypes()
        // Only browsers may remove this. Here it fails, and on iOS 27 it can block for minutes.
        if #available(iOS 26, *) { types.remove(WKWebsiteDataTypeScreenTime) }
        await store.removeData(ofTypes: types, modifiedSince: .distantPast)
    }
}

/// A limit for work that may never end. The work itself goes on after it.
@MainActor struct Limit {
    /// Not `Task.sleep`: that waits for a free thread, and the system may have blocked them all.
    var after: @MainActor (DispatchTimeInterval, @escaping @MainActor @Sendable () -> Void) -> Void = { time, action in
        DispatchQueue.main.asyncAfter(deadline: .now() + time) { MainActor.assumeIsolated(action) }
    }
    private static let log = Logger(subsystem: "io.github.rinrin32.pebble.ios", category: "limit")

    /// Whether the work ended in time.
    func atMost(
        _ time: DispatchTimeInterval, _ name: String, _ work: @escaping @MainActor @Sendable () async -> Void
    ) async -> Bool {
        let (finished, end) = AsyncStream<Bool>.makeStream()
        Task {
            await work()
            end.yield(true)
        }
        after(time) { end.yield(false) }
        for await inTime in finished {
            if !inTime { Self.log.error("\(name, privacy: .public) took too long") }
            return inTime
        }
        return false
    }
}

/// Removes the login, and keeps a note until it is surely gone: closed right after WebKit
/// said "deleted", the app can find the login again at its next start.
@MainActor final class LoginRemoval {
    private struct Note: Codable {
        /// Every login for these is an old one: logging out has not finished.
        var hosts: Set<String> = []
        /// Hashes of the logins that were deleted. A newer login is not among them.
        var deleted: Set<String> = []
    }

    private let data: any WebData
    private let limit: Limit
    private let defaults: UserDefaults
    private var pass = 0
    /// Since the start began to finish an earlier logout. That does not count as done with it.
    private var notedMeanwhile: Set<String> = []
    private var note: Note {
        didSet {
            let isDone = note.hosts.isEmpty && note.deleted.isEmpty
            defaults.set(isDone ? nil : try? JSONEncoder().encode(note), forKey: "loginToRemove")
        }
    }

    init(data: any WebData, limit: Limit, defaults: UserDefaults) {
        (self.data, self.limit, self.defaults) = (data, limit, defaults)
        note =
            defaults.data(forKey: "loginToRemove").flatMap { try? JSONDecoder().decode(Note.self, from: $0) } ?? Note()
    }

    var isPending: Bool { !note.hosts.isEmpty || !note.deleted.isEmpty }

    /// From now on every login for this address is an old one, also after a new start.
    func note(_ address: ServerAddress) {
        note.hosts.insert(address.host)
        notedMeanwhile.insert(address.host)
    }

    /// False if WebKit does not answer. Then the login may still be there.
    func begin(_ address: ServerAddress) async -> Bool {
        note(address)
        return await removeOld(within: .seconds(10)) != nil
    }

    /// Once more after the pages ended: they could have renewed the login.
    func finish(_ address: ServerAddress) async {
        if await removeOld(within: .seconds(3)) != nil { note.hosts.remove(address.host) }
    }

    /// At the start of the app, before anything uses a login.
    func finishEarlier() async -> Bool {
        notedMeanwhile = []
        guard let found = await removeOld(within: .seconds(10)) else { return false }
        note.hosts.formIntersection(notedMeanwhile)
        // Only a start that no longer finds them knows that they are gone.
        if found == 0 { note.deleted = [] }
        return true
    }

    /// How many were found, or nil without an answer. An answer after the limit deletes
    /// nothing: by then there can be a new login.
    private func removeOld(within time: DispatchTimeInterval) async -> Int? {
        pass += 1
        let mine = pass
        let work = Task { () -> Int in
            var count = 0
            for cookie in await data.allCookies() where isOld(cookie) {
                guard pass == mine else { break }
                count += 1
                note.deleted.insert(Self.hash(cookie))
                await data.deleteCookie(cookie)
            }
            return count
        }
        guard await limit.atMost(time, "Removing the login", { _ = await work.value }) else {
            pass += 1
            return nil
        }
        let count = await work.value
        // Stopped by a newer pass, so perhaps not all are gone.
        return pass == mine ? count : nil
    }

    private func isOld(_ cookie: HTTPCookie) -> Bool {
        cookie.name == ServerAddress.loginName
            && (note.hosts.contains(cookie.domain.lowercased()) || note.deleted.contains(Self.hash(cookie)))
    }

    private static func hash(_ cookie: HTTPCookie) -> String {
        SHA256.hash(data: Data(cookie.value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
