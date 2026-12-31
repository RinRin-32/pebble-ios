import Foundation
import PebbleProtocol

/// A chat on pebble, and the node it runs on.
struct Chat: Equatable, Sendable {
    var id: String
    var node: String
}

enum AskProblem: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case switchedOff, noAddress, loggedOut, refused, unreachable(ConnectionCheck)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .switchedOff: "Switch on “Siri and Shortcuts” in pebble's App settings first."
        case .noAddress: "Open pebble and enter its address first."
        case .loggedOut: "Open pebble and log in first."
        case .refused: "pebble could not start the chat."
        case .unreachable(let check): "\(check.message)"
        }
    }
}

/// The few calls the app makes itself, with the login of the web view.
/// There is no call for approvals here, and there must not be one
/// (docs/SAFETY.md, rule 9).
struct PebbleAPI: Sendable {
    let address: ServerAddress
    let cookie: String
    var session = PebbleAPI.session

    static let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    static var config: URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 15
        return config
    }

    func start(_ message: String) async throws -> Chat {
        var request = request("v1/api/cluster/workstreams/new")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            ["node_id": "auto", "persona": "chat", "initial_message": message])
        let (data, response) = try await session.data(for: request)
        let answer = try JSONDecoder().decode(JSONValue.self, from: try check(data, response))
        guard let id = answer["correlation_id"]?.string ?? answer["ws_id"]?.string,
            let node = answer["target_node"]?.string
        else { throw AskProblem.refused }
        return Chat(id: id, node: node)
    }

    /// What the chat is doing, from now on: `thinking`, `running`, `attention`, `idle` or `error`.
    func states(of chat: Chat) async throws -> AsyncThrowingStream<String, any Error> {
        let (bytes, response) = try await session.bytes(for: request(path(chat, "events")))
        _ = try check(Data(), response)
        return AsyncThrowingStream { continuation in
            let reading = Task {
                do {
                    for try await line in bytes.lines where line.hasPrefix("data:") {
                        let event = try? JSONDecoder().decode(JSONValue.self, from: Data(line.dropFirst(5).utf8))
                        guard event?["type"] == "state_change", let state = event?["state"]?.string else { continue }
                        continuation.yield(state)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reading.cancel() }
        }
    }

    /// The last message, if pebble wrote it.
    func answer(in chat: Chat) async throws -> String? {
        let (data, response) = try await session.data(for: request(path(chat, "history")))
        let history = try JSONDecoder().decode(JSONValue.self, from: try check(data, response))
        guard case .array(let messages) = history["messages"], let last = messages.last,
            last["role"] == "assistant", let text = last["content"]?.string, !text.isEmpty
        else { return nil }
        return text
    }

    private func path(_ chat: Chat, _ what: String) -> String {
        "node/\(chat.node)/v1/api/workstreams/\(chat.id)/\(what)"
    }

    private func request(_ path: String) -> URLRequest {
        var request = URLRequest(url: address.url.appending(path: path))
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        return request
    }

    private func check(_ data: Data, _ response: URLResponse) throws -> Data {
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return data
        case 401: throw AskProblem.loggedOut
        case 502...504: throw AskProblem.unreachable(.serverDown)
        default: throw AskProblem.refused
        }
    }
}
