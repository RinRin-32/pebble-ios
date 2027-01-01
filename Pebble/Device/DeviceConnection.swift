import Foundation
import Network
import Observation
import PebbleProtocol
import UIKit
import os

/// The connection that lets pebble ask this phone for what is switched on.
/// It is open only while the app is in front or answers a question of Siri, something
/// is switched on and the person is logged in.
@MainActor @Observable
final class DeviceConnection {
    enum State: Equatable { case off, loggedOut, connecting, connected, notSupported, waiting, held(Hold) }
    typealias Handler = @Sendable (DeviceRequest) async -> Result<JSONValue, DeviceError>

    /// What the connection needs from outside. Tests put their own here.
    struct Surroundings {
        var status: @MainActor () -> DeviceStatus
        /// The login for an address, or nil. Asked for before each attempt and not kept.
        var login: @MainActor (ServerAddress) async -> String?
        var connect: @MainActor (ServerAddress, String) -> any DeviceSocket = { WebSocket(address: $0, cookie: $1) }
        var sleep: @MainActor (Duration) async -> Void = { try? await pause(for: $0) }
        var now: @MainActor () -> ContinuousClock.Instant = { .now }
    }

    private(set) var state = State.off
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let handle: Handler
    @ObservationIgnored private let around: Surroundings
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var socket: (any DeviceSocket)?
    @ObservationIgnored private var queue: RequestQueue?
    @ObservationIgnored private var sent: DeviceStatus?
    @ObservationIgnored private var backoff = Backoff()
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private let log = Logger(subsystem: "io.github.rinrin32.pebble.ios", category: "device")

    /// A connection that lasted this long was a good one: the next wait is short again.
    static let steady = Duration.seconds(60)

    init(settings: Settings, around: Surroundings, handle: @escaping Handler) {
        self.settings = settings
        self.around = around
        self.handle = handle
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.check() }
        }
        network.start(queue: .main)
    }

    /// After a change of settings: connect, disconnect, or tell pebble.
    func settingsChanged() {
        let status = around.status()
        guard settings.address != nil, status.enabled, !suspended else { return stop() }
        if case .held = state { return }
        guard loop != nil else { return start() }
        if state == .connected, sent != status { sendStatus() }
    }

    /// After a new login, or when the connection seems dead.
    func restart() {
        if case .held = state { return }
        connectAgain()
    }

    /// The login is there after all. A connection that is open stays.
    func loginFound() { if socket == nil { restart() } }

    /// Before a logout or a new address. `restart` or a new login opens it again.
    func disconnect() {
        if case .held = state { return }
        stop()
    }

    /// Something was switched off: what is running may no longer be allowed.
    func accessReduced() { queue?.refuseRunning() }

    /// After a new address, or when the person asks for it.
    func connectAgain() {
        stop()
        settingsChanged()
    }

    /// Waits until it is connected, or cannot be for now.
    func settled(within time: Duration) async {
        let end = ContinuousClock.now + time
        while state == .connecting || (state == .off && loop != nil), .now < end, !Task.isCancelled {
            try? await pause(for: .milliseconds(50))
        }
    }

    /// Whether a request is running, for example a change that is being saved.
    var isBusy: Bool { queue?.isRunning == true }

    /// iOS is about to stop the app. Closing now tells pebble at once.
    func suspend() {
        suspended = true
        if case .held = state { return }
        stop()
    }

    func resume() {
        let wasSuspended = suspended
        suspended = false
        if wasSuspended || loop == nil { restart() } else { check() }
    }

    private func start() {
        backoff.reset()
        loop = Task { [weak self] in
            while !Task.isCancelled, let self, let address = self.settings.address {
                guard let cookie = await self.around.login(address) else {
                    if !Task.isCancelled { self.state = .loggedOut }
                    return  // `restart` comes with the login
                }
                if Task.isCancelled { return }
                await self.talk(on: self.around.connect(address, cookie))
                if Task.isCancelled { return }
                if case .held = self.state { return }
                if self.state == .connected || self.state == .connecting { self.state = .waiting }
                await self.around.sleep(self.backoff.next())
            }
        }
    }

    private func stop() {
        loop?.cancel()
        loop = nil
        close()
        state = .off
    }

    private func close() {
        queue?.cancelAll()
        queue = nil
        sent = nil
        socket?.close()
        socket = nil
    }

    /// One connection, from hello until it breaks.
    private func talk(on socket: any DeviceSocket) async {
        if state != .notSupported { state = .connecting }
        self.socket = socket
        let queue = RequestQueue(handle: handle) { [weak self] request, result in
            guard let self, self.socket === socket else { return }
            self.send(.result(id: request.id, result), on: socket)
            self.log.info("\(logLine(request.action, result), privacy: .public)")
        }
        self.queue = queue
        let status = around.status()
        sent = status
        send(
            .hello(
                platform: .ios, deviceID: settings.deviceID, name: UIDevice.current.name,
                appVersion: Bundle.main.version, status: status),
            on: socket)
        let heartbeat = Task { [weak self] in
            while (try? await pause(for: .seconds(30))) != nil { self?.check() }
        }
        defer { heartbeat.cancel() }

        var welcomed: ContinuousClock.Instant?
        while let text = try? await socket.receive() {
            let frame = await Self.read(text)
            guard self.socket === socket else { return }
            switch frame {
            case .welcome(protocolVersion):
                welcomed = around.now()
                state = .connected
                // A switch may have been changed since the hello.
                if sent != around.status() { sendStatus() }
            case .welcome:
                state = .notSupported
                close()
                return
            // Before the welcome there is nothing to ask for.
            case .request where welcomed == nil: break
            case .request(let request): queue.add(request)
            case .cancel(let id): queue.cancel(id)
            case .unknown(let id?):
                send(.result(id: id, .failure(DeviceError(.unsupported, "This device cannot do that."))), on: socket)
            case .unknown(nil): break
            }
        }
        guard self.socket === socket else { return }
        if let welcomed, around.now() - welcomed >= Self.steady { backoff.reset() }
        if let hold = Hold(closeCode: socket.closeCode) {
            state = .held(hold)
        } else {
            switch socket.httpStatus {
            case 401, 403: state = .loggedOut
            case 404, 405, 426: state = .notSupported
            default: break
            }
        }
        close()
    }

    /// Away from the main thread, so that no message can hold up the app.
    private nonisolated static func read(_ text: String) async -> PebbleFrame { PebbleFrame(text) }

    private func sendStatus() {
        guard let socket else { return }
        let status = around.status()
        sent = status
        send(.status(status), on: socket)
    }

    private func send(_ frame: AppFrame, on socket: any DeviceSocket) {
        if let text = try? frame.encoded() { socket.send(text) }
    }

    /// Finds out whether the connection survived. A dead one would otherwise
    /// go unnoticed for minutes after a change of network.
    private func check() {
        guard let socket, state == .connected else {
            // Waiting for the next attempt: try now.
            if loop != nil, state == .waiting { restart() }
            return
        }
        Task { [weak self] in
            guard await !socket.isAlive(), let self, self.socket === socket else { return }
            self.restart()
        }
    }
}

extension Bundle {
    var version: String { infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
}
