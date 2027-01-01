import AVFoundation
import Foundation
import WebKit
import os

/// Looking for the hang of `lockingEndsVoiceMode(.afterACall)` on GitHub's Mac. To be removed again.
/// It has a thread of its own: the main thread and those of Swift's tasks may all be stuck.
final class Trace: Sendable {
    private struct State {
        var step = "start"
        var page = ""
        var since = ContinuousClock.now
        var mainSeen = ContinuousClock.now
        var taskSeen = ContinuousClock.now
        var ended = false
        var samples = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    init() {
        let thread = Thread { [self] in watch() }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func step(_ step: String) {
        state.withLock { ($0.step, $0.since) = (step, .now) }
        Self.say("step: \(step)")
    }
    func page(_ page: String) { state.withLock { $0.page = page } }
    func end() { state.withLock { $0.ended = true } }

    static func say(_ text: String) {
        FileHandle.standardError.write(
            Data("TRACE \(Date.now.formatted(.iso8601.time(includingFractionalSeconds: true))) \(text)\n".utf8))
    }

    private func watch() {
        var turn = 0
        while !state.withLock({ $0.ended }) {
            DispatchQueue.main.async { [self] in state.withLock { $0.mainSeen = .now } }
            Task.detached { [self] in state.withLock { $0.taskSeen = .now } }
            if turn % 4 == 0 {
                // It may block too, so not on this thread.
                DispatchQueue.global().async {
                    let audio = AVAudioSession.sharedInstance()
                    Self.say(
                        "audio session: \(audio.category.rawValue) \(audio.mode.rawValue), other sound \(audio.isOtherAudioPlaying)"
                    )
                }
            }
            Thread.sleep(forTimeInterval: 1)
            let now = state.withLock { $0 }
            let (main, step) = (ContinuousClock.now - now.mainSeen, ContinuousClock.now - now.since)
            Self.say(
                "in \"\(now.step)\" for \(step.components.seconds) s, main thread answered \(main.components.seconds) s ago, "
                    + "tasks \((ContinuousClock.now - now.taskSeen).components.seconds) s ago, page: \(now.page)")
            // CI sees the file and samples this process from outside.
            if main > .seconds(4) || step > .seconds(8), now.samples < 4, turn % 5 == 0 {
                state.withLock { $0.samples += 1 }
                try? "\(ProcessInfo.processInfo.processIdentifier)".write(
                    toFile: "/tmp/pebble-stuck", atomically: true, encoding: .utf8)
            }
            turn += 1
        }
    }
}
