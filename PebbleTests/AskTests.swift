import AppIntents
import Foundation
import PebbleProtocol
import Testing
import UIKit
import os

@testable import Pebble

/// Plays pebble's web server for one test.
final class FakeServer: URLProtocol {
    struct State {
        var calls: [String] = []
        var events = ""
        /// Answers to `history`, one after the other.
        var histories: [String] = []
        var status = 200
        /// The answer to the question gets lost with this error.
        var error: URLError.Code?
        /// A new chat gets no answer at all.
        var isSilent = false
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
        if let error = Self.state.withLock({ state in
            if state.error != nil { state.calls.append(path) }
            return state.error
        }) {
            client?.urlProtocol(self, didFailWithError: URLError(error))
            return
        }
        let (method, cookie) = (request.httpMethod ?? "", request.value(forHTTPHeaderField: "Cookie"))
        if method == "POST",
            Self.state.withLock({ state in
                if state.isSilent { state.calls.append(path) }
                return state.isSilent
            })
        {
            return
        }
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

    @Test(arguments: [
        (401, AskProblem.loggedOut), (400, .refused), (503, .unreachable(.serverDown)),
        (500, .maybeAsked), (502, .maybeAsked), (504, .maybeAsked),
    ])
    func tellsWhatIsWrong(status: Int, problem: AskProblem) async {
        await #expect(throws: problem) { try await ask(.init(status: status)) }
        #expect(calls().count == 1)
    }

    /// Only errors from before sending may lead the person to ask again.
    @Test(arguments: [
        (URLError.Code.timedOut, AskProblem.maybeAsked), (.networkConnectionLost, .maybeAsked),
        (.badServerResponse, .maybeAsked), (.notConnectedToInternet, .unreachable(.offline)),
        (.cannotFindHost, .unreachable(.unknownName)), (.cannotConnectToHost, .unreachable(.noAnswer)),
        (.serverCertificateUntrusted, .unreachable(.badCertificate)),
    ])
    func aLostAnswerIsNotAskedTwice(error: URLError.Code, problem: AskProblem) async {
        await #expect(throws: problem) { try await ask(.init(error: error)) }
        #expect(calls().count == 1)
    }

    @Test func aLongQuestionIsNotCut() async throws {
        let api = PebbleAPI(
            address: try ServerAddress("https://pebble.example.com"), cookie: "a=b",
            session: FakeServer.session(.init()))
        // Python counts the parts of a composed character.
        for text in [String(repeating: "x", count: 4097), String(repeating: "e\u{301}", count: 2049)] {
            await #expect(throws: AskProblem.tooLong) { try await Ask(api: api).run(text) }
        }
        #expect(calls().isEmpty)
    }

    /// Also not from an unlocked Apple Watch.
    @Test func askingNeedsAnUnlockedPhone() {
        #expect(AskPebble.authenticationPolicy == .requiresLocalDeviceAuthentication)
        #expect(NewChat.authenticationPolicy == .requiresLocalDeviceAuthentication)
        #expect(StartVoiceMode.authenticationPolicy == .requiresLocalDeviceAuthentication)
        #expect(NewChat.openAppWhenRun && StartVoiceMode.openAppWhenRun)
    }

    @Test func answersAreSpokenPlain() {
        #expect("## Title\n- **One** and `two`\n1. [Link](https://example.com)".spoken == "Title\nOne and two\n1. Link")
        let long = String(repeating: "A sentence here. ", count: 100).spoken
        #expect(long.count < 650 && long.hasSuffix("A sentence here… The rest is in pebble."))
    }
}

/// Questions through the model: what ends them, and what they may use.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) final class QuestionTests {
    private let defaults: UserDefaults
    private let name: String
    private let address = try! ServerAddress("http://localhost:1")
    private var state = UIApplication.State.active
    private var isUnlocked = true
    private let notices = NotificationCenter()

    init() { (defaults, name) = testDefaults() }
    deinit { UserDefaults.standard.removePersistentDomain(forName: name) }

    private func model(_ server: FakeServer.State) -> AppModel {
        let login = HTTPCookie(properties: [
            .name: ServerAddress.loginName, .value: "x", .domain: "localhost", .path: "/",
            .expires: Date.now + 3600,
        ])!
        let settings = Settings(defaults: defaults)
        settings.use(address)
        settings.shortcuts = true
        settings.access.calendar = true
        return AppModel(
            settings: settings, data: FakeData([login]), limit: Limit { _, _ in },
            look: { Allowed(entries: [.event], location: false) },
            phone: Phone(
                state: { [unowned self] in state }, isUnlocked: { [weak self] in self?.isUnlocked ?? true },
                notices: notices),
            web: FakeServer.session(server))
    }

    /// pebble is at work and does not end by itself.
    private static let working = FakeServer.State(
        events: "data: {\"type\": \"state_change\", \"state\": \"thinking\"}\n\n", hangs: true)

    private func calls() -> [String] { FakeServer.state.withLock { $0.calls } }
    private func untilAsked() async {
        while !calls().contains(where: { $0.hasSuffix("/events") }) { await Task.yield() }
    }
    private func request(_ action: Action, chat: String) -> DeviceRequest {
        DeviceRequest(
            id: "1", session: ChatSession(id: chat, title: ""), action: action, params: [:],
            deadline: .now + .seconds(5))
    }

    enum End: CaseIterable { case switchOff, logOut, newAddress, lock }

    @Test(arguments: End.allCases) func aRunningQuestionStops(_ end: End) async throws {
        let model = model(Self.working)
        let visit = Task { try await model.ask("Hi") }
        await untilAsked()
        let problem: AskProblem
        switch end {
        case .switchOff:
            model.settings.shortcuts = false
            problem = .switchedOff
        case .logOut:
            await model.logOut()
            problem = .loggedOut
        case .newAddress:
            await model.use(try ServerAddress("http://localhost:2"))
            problem = .loggedOut
        case .lock:
            notices.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
            problem = .locked
        }
        await #expect(throws: problem) { try await visit.value }
        #expect(!calls().contains { $0.hasSuffix("/history") })
        // Nor does it go on in the app afterwards.
        model.open(Chat(id: "c1", node: "n1"), from: 0)
        #expect(model.page.waiting == nil)
    }

    @Test func aQuestionGoesOnInTheApp() async throws {
        let model = model(.init(events: "data: {\"type\": \"state_change\", \"state\": \"attention\"}\n\n"))
        let (outcome, visit) = try await model.ask("Hi")
        let chat = Chat(id: "c1", node: "n1")
        #expect(outcome == .later(chat))
        model.showsSettings = true
        model.open(chat, from: visit)
        #expect(model.page.waiting == .open(chat) && !model.showsSettings)
    }

    @Test func aLockedPhoneAsksNothing() async {
        let model = model(Self.working)
        isUnlocked = false
        await #expect(throws: AskProblem.locked) { try await model.ask("Hi") }
        #expect(calls().isEmpty)
    }

    /// Siri can start the app without opening it.
    @Test func connectsOnlyInFront() async {
        state = .background
        let model = model(.init())
        model.permissionsChanged()
        await model.device.settled(within: .seconds(1))
        #expect(model.device.state == .off)
        state = .active
        model.phaseChanged(.active)
        await model.device.settled(within: .seconds(5))
        #expect(model.device.state != .off)
    }

    @Test(arguments: [
        (Action.calendarList, "your calendar"), (.reminderLists, "your reminders"), (.locationGet, "your location"),
    ])
    func aQuestionFromBehindGetsNothingOfThePhone(action: Action, what: String) async throws {
        state = .background
        let model = model(Self.working)
        let asked = Task { try await model.ask("Hi") }
        await untilAsked()
        // Another chat is refused as well, but says nothing about this question.
        for chat in ["other", "c1"] {
            guard case .failure(let error) = await model.answer(request(action, chat: chat)) else {
                Issue.record("answered \(chat)")
                continue
            }
            #expect(error == .notInFront)
        }
        #expect(
            try await asked.value.0
                == .needsApp(Ask.Need(chatID: "c1", what: what), Chat(id: "c1", node: "n1")))
        #expect(model.device.state == .off, "closed again")
    }

    @Test func aTypedAddressIsNotDropped() {
        let model = model(.init())
        (model.showsSettings, model.hasUnsavedAddress) = (true, true)
        #expect(throws: AskProblem.notSaved) { try model.openFromShortcut(.newChat) }
        #expect(model.showsSettings)
    }
}
