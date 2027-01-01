import Foundation
import PebbleProtocol

/// A chat on pebble, and the node it runs on.
struct Chat: Equatable, Sendable {
    var id: String
    var node: String
}

enum AskProblem: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case switchedOff, noAddress, loggedOut, locked, notSaved, tooLong, refused, unreachable(ConnectionCheck)
    /// It may have arrived, so trying again could start a second chat.
    case maybeAsked

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .switchedOff: "Switch on “Siri and Shortcuts” in pebble's App settings first."
        case .noAddress: "Open pebble and enter its address first."
        case .loggedOut: "Open pebble and log in first."
        case .locked: "The phone was locked. If pebble got the question, the answer is in the app."
        case .notSaved: "The address in pebble's App settings is not saved yet. Save it or discard it first."
        case .tooLong: "This is too long. pebble takes up to \(PebbleAPI.maxQuestion) characters here."
        case .maybeAsked: "pebble may have got it. Look in pebble before you try again."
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
    /// pebble cuts a first message here without a word. Counted as Python does.
    static let maxQuestion = 4096

    static let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    static var config: URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 15
        return config
    }

    func start(_ message: String, files: [Upload] = []) async throws -> Chat {
        var request = request("v1/api/cluster/workstreams/new")
        request.httpMethod = "POST"
        let meta = try JSONEncoder().encode(["node_id": "auto", "persona": "chat", "initial_message": message])
        if files.isEmpty {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = meta
        } else {
            let boundary = "pebble-\(UUID().uuidString)"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.form(meta, files, boundary: boundary)
            request.timeoutInterval = 60
        }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            guard (error as? URLError)?.isBeforeSending == true else { throw AskProblem.maybeAsked }
            throw AskProblem.unreachable(ConnectionCheck(error, address: address, tailscaleOn: Tailscale.isOn))
        }
        // 503 is pebble's own "nothing can take this". The others can come after the chat began.
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 500, status != 503 { throw AskProblem.maybeAsked }
        let body = try check(data, response)
        let answer = try? JSONDecoder().decode(JSONValue.self, from: body)
        guard let id = answer?["correlation_id"]?.string ?? answer?["ws_id"]?.string,
            let node = answer?["target_node"]?.string
        else { throw AskProblem.maybeAsked }
        return Chat(id: id, node: node)
    }

    static func form(_ meta: Data, _ files: [Upload], boundary: String) -> Data {
        var body = Data()
        func part(_ header: String, _ data: Data) {
            body += Data("--\(boundary)\r\nContent-Disposition: form-data; \(header)\r\n\r\n".utf8) + data
            body += Data("\r\n".utf8)
        }
        part("name=\"meta\"", meta)
        for file in files {
            // A name must not be able to end its header.
            let name = file.name.filter { !$0.isNewline && $0 != "\"" && $0 != "\\" }
            part("name=\"file\"; filename=\"\(name)\"\r\nContent-Type: \(file.type)", file.data)
        }
        return body + Data("--\(boundary)--\r\n".utf8)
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
        case 503: throw AskProblem.unreachable(.serverDown)
        default: throw AskProblem.refused
        }
    }
}

extension URLError {
    /// Nothing was sent for certain. After any other error the server may have the request.
    fileprivate var isBeforeSending: Bool {
        switch code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive, .cannotFindHost,
            .dnsLookupFailed, .cannotConnectToHost, .secureConnectionFailed, .serverCertificateUntrusted,
            .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            true
        default: false
        }
    }
}
