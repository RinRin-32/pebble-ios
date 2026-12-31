import Foundation
import PebbleProtocol
import Testing

@testable import Pebble

@Suite struct DeviceRulesTests {
    @Test func offersOnlyWhatIsOnAndAllowed() {
        let status = DeviceStatus(Access(calendar: true, reminders: true)) { $0 == .event }
        #expect(status.enabled && status.capabilities == ["calendar"])
        #expect(status.permissions == ["calendar": true, "reminders": false, "changes": false])
        #expect(!DeviceStatus(Access()) { _ in true }.enabled)
    }

    @Test func closeCodes() {
        #expect(Hold(closeCode: 4000) == .replaced)
        #expect(Hold(closeCode: 4003) == .disconnected)
        #expect(Hold(closeCode: 4008) == .tooMany)
        for code in [0, 1000, 1001, 1006, 4001] { #expect(Hold(closeCode: code) == nil, "\(code)") }
    }
}

@Test func backoffGrowsToAMinute() {
    var backoff = Backoff()
    let waits = (0..<8).map { _ in backoff.next(spread: 1) }
    #expect(waits == [1, 2, 4, 8, 16, 32, 60, 60].map { Duration.seconds($0) })
    backoff.reset()
    #expect(backoff.next(spread: 1) == .seconds(1))
}

@Test func logsHoldNoContent() {
    let entry: JSONValue = ["event": ["title": "Dentist"]]
    #expect(logLine(.calendarCreate, .success(entry)) == "calendar_create: ok")
    let refused = DeviceError(.denied, "“Family” cannot be changed.")
    #expect(logLine(.calendarUpdate, .failure(refused)) == "calendar_update: denied")
}

@MainActor @Suite struct RequestQueueTests {
    private let answers: AsyncStream<String>
    private let queue: RequestQueue

    /// Requests with the action `calendarEvents` work until they are cancelled.
    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        answers = stream
        queue = RequestQueue { request in
            if request.action == .calendarEvents { try? await Task.sleep(for: .seconds(3600)) }
            return .success(.string(request.id))
        } reply: { request, result in
            if case .failure(let error) = result {
                continuation.yield("\(request.id) \(error.code.rawValue)")
            } else {
                continuation.yield(request.id)
            }
        }
    }

    private func add(_ id: String, stuck: Bool = false, timeout: Duration = .seconds(3600)) {
        queue.add(
            DeviceRequest(
                id: id, session: ChatSession(id: "c", title: ""), action: stuck ? .calendarEvents : .calendarList,
                deadline: .now + timeout))
    }

    private func first(_ count: Int) async -> [String] {
        var found: [String] = []
        for await answer in answers.prefix(count) { found.append(answer) }
        return found
    }

    @Test(.timeLimit(.minutes(1))) func inOrder() async {
        for id in ["a", "b", "c"] { add(id) }
        #expect(await first(3) == ["a", "b", "c"])
    }

    @Test(.timeLimit(.minutes(1))) func timeoutThenTheNext() async {
        add("stuck", stuck: true, timeout: .milliseconds(20))
        add("late", timeout: .zero)
        add("next")
        #expect(await first(3) == ["stuck timeout", "late timeout", "next"])
    }

    /// "next" can only run once "running" has ended, so nothing else can follow.
    @Test(.timeLimit(.minutes(1))) func cancelledIsNotAnswered() async {
        add("running", stuck: true)
        add("waiting")
        add("next")
        queue.cancel("waiting")
        queue.cancel("running")
        #expect(await first(1) == ["next"])
    }
}
