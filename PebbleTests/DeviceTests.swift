import Foundation
import PebbleProtocol
import Testing

@testable import Pebble

@Suite struct DeviceRulesTests {
    @Test func offersOnlyWhatIsOnAndAllowed() {
        let status = DeviceStatus(Access(calendar: true, reminders: true), hasLocation: true) { $0 == .event }
        #expect(status.enabled && status.capabilities == ["calendar"])
        #expect(status.permissions == ["calendar": true, "reminders": false, "changes": false, "location": true])
        #expect(DeviceStatus(Access(location: true), hasLocation: true) { _ in false }.capabilities == ["location"])
        #expect(!DeviceStatus(Access(location: true), hasLocation: false) { _ in true }.enabled)
        #expect(!DeviceStatus(Access(), hasLocation: true) { _ in true }.enabled)
    }

    @Test func lessAccessIsNoticed() {
        let all = Access(
            calendar: true, reminders: true, changes: true, calendarIDs: ["a", "b"], listIDs: ["c"],
            location: true, exactLocation: true)
        #expect(!all.isReduced(from: all) && !all.isReduced(from: Access()) && Access().isReduced(from: all))
        for change: (inout Access) -> Void in [
            { $0.calendar = false }, { $0.reminders = false }, { $0.changes = false },
            { $0.calendarIDs = ["a", "d"] }, { $0.listIDs = [] }, { $0.location = false },
            { $0.exactLocation = false },
        ] {
            var less = all
            change(&less)
            #expect(less.isReduced(from: all), "\(less)")
        }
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

    /// These work until they are cancelled: `calendarEvents`, `calendarCreate`, which has saved by
    /// then, `calendarDelete`, which has not, and `calendarUpdate`, which does not know.
    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        answers = stream
        queue = RequestQueue { request in
            if request.action != .calendarList { try? await Task.sleep(for: .seconds(3600)) }
            if request.action == .calendarDelete { return .failure(DeviceError(.failed, "Cancelled")) }
            if request.action == .calendarUpdate { return .failure(.maybeSaved) }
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
        add(id, stuck ? .calendarEvents : .calendarList, timeout: timeout)
    }

    private func add(_ id: String, _ action: Action, timeout: Duration = .seconds(3600)) {
        queue.add(
            DeviceRequest(
                id: id, session: ChatSession(id: "c", title: ""), action: action,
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

    @Test(.timeLimit(.minutes(1))) func lessAccessStopsWhatRuns() async {
        add("running", stuck: true)
        add("next")
        queue.refuseRunning()
        #expect(await first(2) == ["running off", "next"])
    }

    @Test(.timeLimit(.minutes(1))) func aSavedChangeIsNotReportedAsStopped() async {
        for (id, action) in [("saved", Action.calendarCreate), ("not", .calendarDelete), ("maybe", .calendarUpdate)] {
            add(id, action)
        }
        var found: [String] = []
        for _ in 0..<3 {
            queue.refuseRunning()
            found += await first(1)
        }
        #expect(found == ["saved", "not off", "maybe timeout"])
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
