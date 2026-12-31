import Foundation

/// One WebSocket to pebble. Behind a protocol so that tests can play pebble.
@MainActor
protocol DeviceSocket: AnyObject {
    func send(_ text: String)
    /// The next text message. Throws once the connection has ended.
    func receive() async throws -> String
    /// Whether an answer to a ping came in time.
    func isAlive() async -> Bool
    func close()
    /// How it ended: the close code of pebble, or the HTTP status of a refused handshake.
    var closeCode: Int { get }
    var httpStatus: Int? { get }
}

final class WebSocket: DeviceSocket {
    /// Requests are small. A bigger frame ends the connection instead of keeping the phone busy.
    static let maxIncoming = 256 * 1024

    private let task: URLSessionWebSocketTask
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    init(address: ServerAddress, cookie: String) {
        var request = URLRequest(url: address.deviceSocket)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        task = Self.session.webSocketTask(with: request)
        task.maximumMessageSize = Self.maxIncoming
        task.resume()
    }

    func send(_ text: String) {
        task.send(.string(text)) { _ in }  // a failure also ends `receive`
    }

    func receive() async throws -> String {
        while true {
            if case .string(let text) = try await task.receive() { return text }
        }
    }

    func isAlive() async -> Bool {
        let (answers, answer) = AsyncStream.makeStream(of: Bool.self)
        task.sendPing { @Sendable in answer.yield($0 == nil) }
        let clock = Task {
            try? await Task.sleep(for: .seconds(4))
            answer.yield(false)
        }
        defer { clock.cancel() }
        for await alive in answers { return alive }
        return false
    }

    func close() { task.cancel(with: .goingAway, reason: nil) }
    var closeCode: Int { task.closeCode.rawValue }
    var httpStatus: Int? { (task.response as? HTTPURLResponse)?.statusCode }
}
