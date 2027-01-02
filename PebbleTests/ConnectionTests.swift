import Foundation
import PebbleProtocol
import Testing

@testable import Pebble

/// Plays pebble: the test puts messages in and reads what the app sent.
@MainActor private final class FakeSocket: DeviceSocket {
    let sent: AsyncStream<JSONValue>
    private let sending: AsyncStream<JSONValue>.Continuation
    private let incoming: AsyncThrowingStream<String, any Error>
    private let messages: AsyncThrowingStream<String, any Error>.Continuation
    private(set) var isClosed = false
    /// Messages still arrive after `close`, as they can from the network.
    var lingers = false
    var closeCode = 0
    var httpStatus: Int?

    init() {
        (sent, sending) = AsyncStream.makeStream()
        (incoming, messages) = AsyncThrowingStream.makeStream()
    }

    func say(_ text: String) { messages.yield(text) }
    func end(code: Int = 0, status: Int? = nil) {
        (closeCode, httpStatus) = (code, status)
        messages.finish()
    }

    func send(_ text: String) {
        if let json = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) { sending.yield(json) }
    }
    func receive() async throws -> String {
        // In a task of its own: a cancelled reader must not hide what still arrives.
        try await Task { [incoming] in
            for try await text in incoming { return text }
            throw CancellationError()
        }.value
    }
    func isAlive() async -> Bool { true }
    func close() {
        isClosed = true
        if !lingers { messages.finish() }
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) final class ConnectionTests {
    private static let welcome = #"{"type":"welcome","protocol":1}"#
    private let defaults: UserDefaults
    private let name: String
    private let settings: Settings
    private var now = ContinuousClock.now
    private var login: String? = "turnstone_auth_console=x"
    private let sockets: AsyncStream<FakeSocket>
    private let waits: AsyncStream<Duration>
    private var device: DeviceConnection!
    private let handled = Handled()
    private actor Handled {
        var ids: [String] = []
        func add(_ id: String) { ids.append(id) }
    }

    init() throws {
        (defaults, name) = testDefaults()
        settings = Settings(defaults: defaults)
        settings.use(try ServerAddress("https://pebble.example.com"))
        settings.access.calendar = true
        let (sockets, socket) = AsyncStream.makeStream(of: FakeSocket.self)
        let (waits, wait) = AsyncStream.makeStream(of: Duration.self)
        (self.sockets, self.waits) = (sockets, waits)
        let settings = settings
        device = DeviceConnection(
            settings: settings,
            around: .init(
                status: { DeviceStatus(settings.access, hasLocation: false) { _ in true } },
                login: { [weak self] _ in self?.login },
                connect: { _, _ in
                    let new = FakeSocket()
                    socket.yield(new)
                    return new
                },
                sleep: { wait.yield($0) },
                now: { [weak self] in self?.now ?? .now })
        ) { [handled] in
            await handled.add($0.id)
            return .success(.string($0.id))
        }
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: name) }

    private func next<T: Sendable>(_ stream: AsyncStream<T>) async throws -> T {
        for await value in stream { return value }
        throw CancellationError()
    }

    private func request(_ id: String) -> String {
        #"{"type":"request","id":"\#(id)","session":{"id":"c","title":""},"action":"calendar_list"}"#
    }

    /// A new connection after its hello.
    private func connect() async throws -> FakeSocket {
        let socket = try await next(sockets)
        #expect(try await next(socket.sent)["type"] == "hello")
        return socket
    }

    @Test func answersAfterTheWelcomeOnly() async throws {
        device.settingsChanged()
        let socket = try await connect()
        socket.say(request("early"))
        socket.say(Self.welcome)
        socket.say(request("later"))
        // "early" would have been answered first.
        #expect(try await next(socket.sent)["id"] == "later")
        #expect(device.state == .connected)
    }

    @Test func nothingOnMeansNoConnection() async throws {
        device.settingsChanged()
        let socket = try await connect()
        settings.access.calendar = false
        device.settingsChanged()
        #expect(socket.isClosed && device.state == .off)
    }

    @Test func aSwitchIsToldToPebble() async throws {
        device.settingsChanged()
        let socket = try await connect()
        socket.say(Self.welcome)
        socket.say(request("a"))
        #expect(try await next(socket.sent)["id"] == "a")
        settings.access.changes = true
        device.settingsChanged()
        #expect(try await next(socket.sent)["permissions"]?["changes"] == .bool(true))
    }

    @Test func shortConnectionsWaitLongerEachTime() async throws {
        device.settingsChanged()
        for (lasted, least, most) in [(0, 0.8, 1.2), (59, 1.6, 2.4), (60, 0.8, 1.2)] {
            let socket = try await connect()
            socket.say(Self.welcome)
            socket.say(request("a"))
            _ = try await next(socket.sent)
            now += .seconds(lasted)
            socket.end()
            let wait = try await next(waits)
            #expect(wait >= .seconds(least) && wait <= .seconds(most), "after \(lasted) s: \(wait)")
        }
    }

    @Test func disconnectedInPebbleStaysSo() async throws {
        device.settingsChanged()
        let socket = try await connect()
        socket.say(Self.welcome)
        socket.end(code: 4003)
        while device.state != .held(.disconnected) { await Task.yield() }
        device.settingsChanged()
        device.restart()
        device.suspend()
        device.resume()
        #expect(device.state == .held(.disconnected))
        device.connectAgain()
        _ = try await connect()
    }

    /// The login is found late, and it is the one this connection has.
    @Test func aFoundLoginOpensOnlyWhatWaitsForIt() async throws {
        login = nil
        device.settingsChanged()
        while device.state != .loggedOut { await Task.yield() }
        login = "turnstone_auth_console=x"
        device.loginFound()
        let socket = try await connect()
        socket.say(Self.welcome)
        while device.state != .connected { await Task.yield() }
        device.loginFound()
        #expect(device.state == .connected && !socket.isClosed)
    }

    @Test func withoutALoginNothingIsSent() async throws {
        login = nil
        device.settingsChanged()
        while device.state != .loggedOut { await Task.yield() }
        login = "turnstone_auth_console=x"
        device.restart()
        _ = try await connect()
    }

    @Test func theOldConnectionHasNoSay() async throws {
        device.settingsChanged()
        let old = try await connect()
        old.lingers = true
        old.say(Self.welcome)
        old.say(request("a"))
        #expect(try await next(old.sent)["id"] == "a")
        device.restart()
        let new = try await connect()
        old.say(Self.welcome)
        old.say(request("old"))
        old.end(code: 4003)
        for _ in 0..<1000 { await Task.yield() }
        #expect(device.state == .connecting)
        new.say(Self.welcome)
        new.say(request("b"))
        #expect(try await next(new.sent)["id"] == "b")
        #expect(await handled.ids == ["a", "b"])
        #expect(device.state == .connected)
    }

    @Test func disconnectingEndsItUntilTheNextLogin() async throws {
        device.settingsChanged()
        let socket = try await connect()
        device.disconnect()
        #expect(socket.isClosed && device.state == .off)
        device.restart()
        _ = try await connect()
    }

    @Test func suspendingCloses() async throws {
        device.settingsChanged()
        let socket = try await connect()
        device.suspend()
        #expect(socket.isClosed)
        device.resume()
        _ = try await connect()
    }
}

/// A real socket against the smallest possible limit check: the size is set where it counts.
@MainActor @Test func incomingFramesAreSmall() { #expect(WebSocket.maxIncoming == 256 * 1024) }
