import AppIntents
import Foundation
import Testing
import os

@testable import Pebble

/// Plays pebble's web server for one test.
private final class FakeServer: URLProtocol {
    struct State {
        var calls: [String] = []
        var events = ""
        /// Answers to `history`, one after the other.
        var histories: [String] = []
        var status = 200
        /// The events stay open, as with a long answer.
        var hangs = false
        var cookie: String?
    }
    static let state = OSAllocatedUnfairLock(initialState: State())

    static func session(_ start: State) -> URLSession {
        state.withLock { $0 = start }
        let config = PebbleAPI.config
        config.protocolClasses = [FakeServer.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let path = request.url!.path()
        let (method, cookie) = (request.httpMethod ?? "", request.value(forHTTPHeaderField: "Cookie"))
        let (status, body, hangs) = Self.state.withLock { state -> (Int, String, Bool) in
            state.calls.append("\(method) \(path)")
            state.cookie = cookie
            if path.hasSuffix("/events") { return (200, state.events, state.hangs) }
            if path.hasSuffix("/history") { return (200, state.histories.removeFirst(), false) }
            return (state.status, #"{"status":"ok","correlation_id":"c1","target_node":"n1"}"#, false)
        }
        // Without a type URLSession keeps the first bytes back to guess one.
        let type = path.hasSuffix("/events") ? "text/event-stream" : "application/json"
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        if !hangs { client?.urlProtocolDidFinishLoading(self) }
    }
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct AskTests {
    private static let chat = Chat(id: "c1", node: "n1")
    private static let asked = #"{"messages":[{"role":"user","content":"Hi"}]}"#
    private static let answered =
        #"{"messages":[{"role":"user","content":"Hi"},{"role":"assistant","content":"Hello"}]}"#

    private func states(_ names: String...) -> String {
        "retry: 4000\n\ndata: {\"type\": \"connected\"}\n\n"
            + names.map { "id: 1\ndata: {\"type\": \"state_change\", \"state\": \"\($0)\"}\n\n" }.joined()
    }

    private func ask(_ state: FakeServer.State, patience: Duration = .seconds(30)) async throws -> Ask.Outcome {
        let api = PebbleAPI(
            address: try ServerAddress("https://pebble.example.com"), cookie: "a=b", session: FakeServer.session(state))
        return try await Ask(api: api, patience: patience).run("Hi")
    }

    private func calls() -> [String] { FakeServer.state.withLock { $0.calls } }

    /// `idle` comes also before pebble has begun: then there is no answer yet.
    @Test func waitsForTheAnswer() async throws {
        let server = FakeServer.State(
            events: states("idle", "thinking", "idle"), histories: [Self.asked, Self.answered], hangs: true)
        #expect(try await ask(server) == .answered("Hello", Self.chat))
        #expect(FakeServer.state.withLock { $0.cookie } == "a=b")
    }

    @Test func onlyKnownCalls() async throws {
        _ = try await ask(.init(events: states("idle"), histories: [Self.answered]))
        #expect(
            calls() == [
                "POST /v1/api/cluster/workstreams/new", "GET /node/n1/v1/api/workstreams/c1/events",
                "GET /node/n1/v1/api/workstreams/c1/history",
            ])
    }

    @Test func approvalsAreLeftToTheApp() async throws {
        let server = FakeServer.State(events: states("running", "attention"), hangs: true)
        let begin = ContinuousClock.now
        #expect(try await ask(server) == .later(Self.chat))
        #expect(.now - begin < .seconds(10), "at once, not because of a time limit")
        #expect(!calls().contains { $0.contains("approve") } && calls().count == 2)
    }

    @Test func longAnswersAndErrorsGoOnInTheApp() async throws {
        #expect(
            try await ask(.init(events: states("thinking"), hangs: true), patience: .milliseconds(50))
                == .later(Self.chat))
        #expect(try await ask(.init(events: states("error"))) == .later(Self.chat))
        // The connection ended before the answer.
        #expect(try await ask(.init(events: states("thinking"))) == .later(Self.chat))
    }

    @Test(arguments: [(401, AskProblem.loggedOut), (400, .refused), (503, .unreachable(.serverDown))])
    func tellsWhatIsWrong(status: Int, problem: AskProblem) async {
        await #expect(throws: problem) { try await ask(.init(status: status)) }
        #expect(calls().count == 1)
    }

    @Test func askingNeedsAnUnlockedPhone() {
        #expect(AskPebble.authenticationPolicy == .requiresAuthentication)
        #expect(NewChat.openAppWhenRun && StartVoiceMode.openAppWhenRun)
    }

    @Test func answersAreSpokenPlain() {
        #expect("## Title\n- **One** and `two`\n1. [Link](https://example.com)".spoken == "Title\nOne and two\n1. Link")
        let long = String(repeating: "A sentence here. ", count: 100).spoken
        #expect(long.count < 650 && long.hasSuffix("A sentence here… The rest is in pebble."))
    }
}
