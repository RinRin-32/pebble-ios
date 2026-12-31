import PebbleProtocol

/// Runs the requests of pebble one at a time, in order, each until its deadline.
@MainActor
final class RequestQueue {
    typealias Answer = Result<JSONValue, DeviceError>

    private let handle: @Sendable (DeviceRequest) async -> Answer
    private let reply: (DeviceRequest, Answer) -> Void
    private var waiting: [DeviceRequest] = []
    private var running: (request: DeviceRequest, work: Task<Answer, Never>)?
    private var answered = false
    private var refused = false

    init(
        handle: @escaping @Sendable (DeviceRequest) async -> Answer,
        reply: @escaping (DeviceRequest, Answer) -> Void
    ) {
        self.handle = handle
        self.reply = reply
    }

    var isRunning: Bool { running != nil }

    func add(_ request: DeviceRequest) {
        waiting.append(request)
        if running == nil { runNext() }
    }

    /// A cancelled request gets no answer. One that already changed something stays done.
    func cancel(_ id: String) {
        waiting.removeAll { $0.id == id }
        if running?.request.id == id { stopRunning() }
    }

    /// Stops the running request and says why. Waiting ones are checked when their turn comes.
    /// A change may be saved already, so its answer waits until that is known.
    func refuseRunning() {
        guard let running else { return }
        if running.request.action.acts { refused = true } else { answer(running.request, .failure(.reduced)) }
        running.work.cancel()
    }

    func cancelAll() {
        waiting = []
        stopRunning()
    }

    private func stopRunning() {
        answered = true
        running?.work.cancel()
    }

    private func runNext() {
        guard !waiting.isEmpty else { return }
        let request = waiting.removeFirst()
        guard request.deadline > .now else {
            reply(request, .failure(.timeout))
            return runNext()
        }
        let work = Task { [handle] in await handle(request) }
        running = (request, work)
        (answered, refused) = (false, false)
        let clock = Task {
            guard (try? await Task.sleep(until: request.deadline, clock: .continuous)) != nil else { return }
            answer(request, .failure(.timeout))
            work.cancel()
        }
        Task {
            let result = await work.value
            clock.cancel()
            if refused, case .failure(let error) = result, error.code != .timeout {
                answer(request, .failure(.reduced))
            } else {
                answer(request, result)
            }
            running = nil
            runNext()
        }
    }

    private func answer(_ request: DeviceRequest, _ result: Answer) {
        guard !answered else { return }
        answered = true
        reply(request, result)
    }
}

extension DeviceError {
    static let reduced = DeviceError(.off, "Stopped: access was changed in the pebble app. Look again.")
    static let timeout = DeviceError(.timeout, "This took too long.")
}
