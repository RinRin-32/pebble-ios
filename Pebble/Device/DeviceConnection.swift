import Foundation
import Network
import Observation
import PebbleProtocol
import UIKit
import os

/// The connection that lets pebble ask this phone for calendar and reminders.
/// It is open only while the app runs, something is switched on and the person
/// is logged in.
@MainActor @Observable
final class DeviceConnection {
    enum State: Equatable { case off, loggedOut, connecting, connected, notSupported, waiting, held(Hold) }

    private(set) var state = State.off
    @ObservationIgnored private let settings: Settings
    /// The login for an address, or nil. It is asked for before each attempt and not kept.
    @ObservationIgnored private let login: (ServerAddress) async -> String?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var queue: RequestQueue?
    @ObservationIgnored private var sent: DeviceStatus?
    @ObservationIgnored private var backoff = Backoff()
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private let service: EntryService
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private let log = Logger(subsystem: "io.github.rinrin32.pebble.ios", category: "device")
    @ObservationIgnored private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    init(settings: Settings, store: any EntryStore, login: @escaping (ServerAddress) async -> String?) {
        self.settings = settings
        self.login = login
        service = EntryService(store: store) { await settings.access }
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.check() }
        }
        network.start(queue: .main)
    }

    private var status: DeviceStatus { DeviceStatus(settings.access, hasAccess: EventKitStore.hasAccess) }

    /// After a change of settings: connect, disconnect, or tell pebble.
    func settingsChanged() {
        guard settings.address != nil, !status.capabilities.isEmpty, !suspended else { return stop() }
        if case .held = state { return }
        guard loop != nil else { return start() }
        if state == .connected, sent != status { sendStatus() }
    }

    /// After a new login, or when the connection seems dead.
    func restart() {
        if case .held = state { return }
        connectAgain()
    }

    /// After a new address, or when the person asks for it.
    func connectAgain() {
        stop()
        settingsChanged()
    }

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
                guard let cookie = await self.login(address) else {
                    if !Task.isCancelled { self.state = .loggedOut }
                    return  // `restart` comes with the login
                }
                if Task.isCancelled { return }
                await self.talk(to: address, cookie: cookie)
                if Task.isCancelled { return }
                if case .held = self.state { return }
                if self.state == .connected || self.state == .connecting { self.state = .waiting }
                try? await Task.sleep(for: self.backoff.next())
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
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    /// One connection, from hello until it breaks.
    private func talk(to address: ServerAddress, cookie: String) async {
        if state != .notSupported { state = .connecting }
        var request = URLRequest(url: address.deviceSocket)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        let socket = session.webSocketTask(with: request)
        self.socket = socket
        let queue = RequestQueue(handle: service.handle) { [weak self] request, result in
            guard let self, self.socket === socket else { return }
            self.send(.result(id: request.id, result), on: socket)
            self.log.info("\(logLine(request.action, result), privacy: .public)")
        }
        self.queue = queue
        socket.resume()
        let status = status
        sent = status
        send(
            .hello(
                platform: .ios, deviceID: settings.deviceID, name: UIDevice.current.name,
                appVersion: Bundle.main.version, status: status),
            on: socket)
        let heartbeat = Task { [weak self] in
            while (try? await Task.sleep(for: .seconds(30))) != nil { self?.check() }
        }
        defer { heartbeat.cancel() }

        while let message = try? await socket.receive() {
            guard self.socket === socket else { return }
            guard case .string(let text) = message else { continue }
            switch PebbleFrame(text) {
            case .welcome(protocolVersion):
                state = .connected
                backoff.reset()
                // A switch may have been changed since the hello.
                if sent != self.status { sendStatus() }
            case .welcome:
                state = .notSupported
                close()
                return
            case .request(let request): queue.add(request)
            case .cancel(let id): queue.cancel(id)
            case .unknown(let id?):
                send(.result(id: id, .failure(DeviceError(.unsupported, "This device cannot do that."))), on: socket)
            case .unknown(nil): break
            }
        }
        guard self.socket === socket else { return }
        if let hold = Hold(closeCode: socket.closeCode.rawValue) {
            state = .held(hold)
        } else {
            switch (socket.response as? HTTPURLResponse)?.statusCode {
            case 401, 403: state = .loggedOut
            case 404, 405, 426: state = .notSupported
            default: break
            }
        }
        close()
    }

    private func sendStatus() {
        guard let socket else { return }
        sent = status
        send(.status(status), on: socket)
    }

    private func send(_ frame: AppFrame, on socket: URLSessionWebSocketTask) {
        guard let text = try? frame.encoded() else { return }
        socket.send(.string(text)) { _ in }  // a failure also ends `receive`
    }

    /// Finds out whether the connection survived. A dead one would otherwise
    /// go unnoticed for minutes after a change of network.
    private func check() {
        guard let socket, state == .connected else {
            // Waiting for the next attempt: try now.
            if loop != nil, state == .waiting { restart() }
            return
        }
        let pong = Pong()
        socket.sendPing { error in Task { @MainActor in pong.came = error == nil } }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.socket === socket, !pong.came else { return }
            self.restart()
        }
    }

    @MainActor private final class Pong { var came = false }
}

extension Bundle {
    var version: String { infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
}
