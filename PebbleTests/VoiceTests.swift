import AVFoundation
import Foundation
import OSLog
import SwiftUI
import UIKit
import WebKit
import XCTest

@testable import Pebble

/// Locking the phone, with pebble's real voice mode and a microphone made up by WebKit.
///
/// Nothing here is `async`: in CI on iOS 27 such tests stood still although the page had answered,
/// perhaps because a waiting Swift task was not run again. So these turn the main run loop
/// themselves, which also empties the main queue, and each wait ends by the clock.
@MainActor final class VoiceTests: XCTestCase {
    override nonisolated func setUpWithError() throws { MainActor.assumeIsolated { WebKitStart.wait() } }

    private let address = try! ServerAddress("http://localhost:59999")
    private var defaults: UserDefaults!
    private var suite = ""
    private var isUnlocked = true
    private var state = UIApplication.State.active
    private var looks = 0
    private var onLook: () -> Void = {}
    private var timesAsked = 0
    private var shown: WKWebView?
    /// Of this test alone: another one must not get its lock.
    private let notices = NotificationCenter()
    private var watch: Watch!
    private var limit = ContinuousClock.now

    // XCTest calls both on the main thread.
    nonisolated override func setUp() {
        nonisolated(unsafe) let test = self
        MainActor.assumeIsolated { test.begin() }
    }
    nonisolated override func tearDown() {
        nonisolated(unsafe) let test = self
        MainActor.assumeIsolated { test.end() }
    }

    private func begin() {
        (defaults, suite) = testDefaults()
        watch = Watch(name)
        limit = .now + .seconds(60)
    }
    private func end() {
        watch.end()
        shown?.removeFromSuperview()
        (shown, onLook) = (nil, {})
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    private static let voice: String = {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../tools/pebble/voice.js")
        return try! String(contentsOf: file.standardized, encoding: .utf8)
    }()

    /// Pebble's voice mode, with a server and sound that do nothing. Real sound opens the Mac's
    /// loudspeaker: on GitHub's Mac that took minutes, and the page answered nothing meanwhile.
    private static let talking = """
        <body><p>The chat</p><script type="module">\(voice)
        window.did = [];
        window.sounds = [];
        window.AudioContext = class extends OfflineAudioContext {
          ended = false;
          constructor() { super(1, 1, 48000); sounds.push(this); }
          get state() { return this.ended ? "closed" : "running"; }
          createMediaStreamSource() { return this.createGain(); }
          async resume() {}
          async suspend() {}
          async close() { this.ended = true; }
        };
        AudioWorklet.prototype.addModule = async () => {};
        window.AudioWorkletNode = function (sound) { return Object.assign(sound.createGain(), { port: {} }); };
        window.WebSocket = class {
          constructor() { did.push("connected"); }
          close() { did.push("disconnected"); }
        };
        openVoiceMode({
          session: { url: "/voice", onApproval() {} },
          onClose: () => did.push("closed"),
        });
        </script></body>
        """
    /// The microphone without voice mode, as for dictation.
    private static let dictating = """
        <body><p>The chat</p><script>
        window.did = [];
        navigator.mediaDevices.getUserMedia({ audio: true }).then((got) => {
          window.got = got;
          did.push("connected");
        });
        </script></body>
        """
    /// Something of voice mode that the app cannot end.
    private static let stuck = dictating.replacing("<p>", with: "<div class='voice'></div><p>")

    /// "Read aloud" as pebble does it, with silence to read: the button is busy while the
    /// sound loads. The second player has no button.
    static let reading = """
        <body><button class="msg-tts-btn"></button><script>
        window.did = [];
        const sound = () => {
          const wav = new DataView(new ArrayBuffer(44 + 160000));
          const text = (at, s) => [...s].forEach((c, i) => wav.setUint8(at + i, c.charCodeAt(0)));
          text(0, "RIFF"); wav.setUint32(4, 160036, true); text(8, "WAVEfmt ");
          wav.setUint32(16, 16, true); wav.setUint16(20, 1, true); wav.setUint16(22, 1, true);
          wav.setUint32(24, 8000, true); wav.setUint32(28, 16000, true); wav.setUint16(32, 2, true);
          wav.setUint16(34, 16, true); text(36, "data"); wav.setUint32(40, 160000, true);
          return new Audio(URL.createObjectURL(new Blob([wav], { type: "audio/wav" })));
        };
        const button = document.querySelector("button");
        window.reading = sound();
        window.other = sound();
        button.onclick = () => { reading.pause(); button.classList.remove("is-playing"); did.push("stopped"); };
        window.load = () => button.classList.add("is-busy");
        window.speak = () => {
          button.classList.add("is-playing");
          reading.play();
          Promise.resolve().then(() => button.classList.remove("is-busy"));
        };
        </script></body>
        """

    private func model(_ html: String) throws -> AppModel {
        let settings = Settings(defaults: defaults)
        settings.shortcuts = true
        let phone = Phone(
            state: { [weak self] in self?.state ?? .active },
            isUnlocked: { [weak self] in
                self?.looks += 1
                self?.onLook()
                return self?.isUnlocked ?? true
            },
            timeBehind: { [weak self] _ in
                self?.timesAsked += 1
                return .invalid
            }, lookAgain: 0.015, notices: notices)
        let model = AppModel(settings: settings, phone: phone)
        settings.use(address)
        model.page.trust(address)
        model.page.view.configuration.preferences.setValue(true, forKey: "mockCaptureDevicesEnabled")
        // WebKit gives a microphone only to a page in a window.
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        try XCTUnwrap(windows.first).addSubview(model.page.view)
        shown = model.page.view
        watch.view = model.page.view
        model.page.view.loadHTMLString(html, baseURL: address.url)
        return model
    }

    private func talk(_ html: String = talking) throws -> AppModel {
        let model = try model(html)
        try untilNot("voice connected") { did(model.page) != "connected" }
        try untilNot("microphone on") { model.page.view.microphoneCaptureState != .active }
        return model
    }

    private struct TooSlow: Error { let verdict: String }
    private func untilNot(_ step: String, _ waits: () -> Bool) throws {
        watch.step(step)
        let end = min(.now + .seconds(25), limit)
        while autoreleasepool(invoking: waits) {
            guard .now < end else { throw TooSlow(verdict: watch.verdict) }
            turn()
        }
    }

    private func did(_ page: PebblePage, line: Int = #line) -> String? { run(page, "did.join(' ')", line: line) }
    private func run(_ page: PebblePage, _ script: String, line: Int = #line) -> String? {
        run(page.view, script, line: line)
    }
    /// Nil also without an answer, which counts as "not yet".
    private func run(_ view: WKWebView, _ script: String, line: Int = #line) -> String? {
        var answer: String?
        _ = answered(script, line: line) { done in
            view.evaluateJavaScript(script) { result, _ in
                answer = result as? String
                done()
            }
        }
        return answer
    }
    /// Does something to the page. Without an answer the test is red: it may not have happened.
    private func act(_ page: PebblePage, _ script: String, line: Int = #line) {
        let isDone = answered(script, line: line) { done in page.view.evaluateJavaScript(script) { _, _ in done() } }
        XCTAssert(isDone, "line \(line) did not happen")
    }
    private func endVoice(_ page: PebblePage, line: Int = #line) {
        XCTAssert(answered("endVoice", line: line) { page.endVoice($0) })
    }

    private func lock(_ sign: Sign, _ model: AppModel) {
        watch.lock()
        if sign == .seen { model.phaseChanged(.background) }
        isUnlocked = false
        switch sign {
        case .told: notices.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        case .seen: break
        case .afterACall:
            NotificationCenter.default.post(
                name: AVAudioSession.interruptionNotification, object: nil,
                userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue])
        }
    }

    /// Holds the main queue, as seen in CI: the run loop goes on, but no task and nothing sent to the
    /// queue. This is so while something sent to the queue turns the run loop.
    private func holdingTheQueue(_ act: @escaping @MainActor () -> Void, while waits: @escaping @MainActor () -> Bool) {
        var (isOver, queueRan) = (false, false)
        DispatchQueue.main.async { [self] in
            DispatchQueue.main.async { queueRan = true }
            autoreleasepool(invoking: act)
            let end = ContinuousClock.now + .seconds(8)
            while autoreleasepool(invoking: waits), .now < end { turn(for: 0.05) }
            XCTAssertFalse(queueRan, "the queue was not held")
            isOver = true
        }
        while !isOver, .now < limit { turn() }
        XCTAssert(isOver, "the queue did not get to it")
    }

    private enum Sign { case told, seen, afterACall }

    // MARK: Throwaway: what ends the capture of a frozen page?

    private func mark(_ text: String, _ pid: pid_t) {
        let alive = pid > 1 && kill(pid, 0) == 0
        Logger(subsystem: "io.github.rinrin32.pebble.ios", category: "diag").error(
            "DIAG \(text, privacy: .public) · frozen process \(pid) \(alive ? "lives" : "gone", privacy: .public)")
        note("DIAG \(text) · frozen process \(pid) \(alive ? "lives" : "gone")")
    }
    private func wait(_ seconds: Double) {
        let end = ContinuousClock.now + .seconds(seconds)
        while .now < end { turn(for: 0.05) }
    }
    /// A talking page on the screen, frozen for 100 s.
    private func frozen() throws -> (AppModel, pid_t) {
        try autoreleasepool {
            let model = try talk(Self.dictating)
            let view = model.page.view
            shown = nil
            let pid = (view.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
            wait(1)
            view.evaluateJavaScript(
                "const end = Date.now() + 100000; while (Date.now() < end) {}; 1", completionHandler: nil)
            wait(1)
            return (model, pid)
        }
    }
    private func watchProcess(_ pid: pid_t, for seconds: Int) {
        let start = ContinuousClock.now
        while .now - start < .seconds(seconds) {
            wait(0.1)
            if kill(pid, 0) != 0 { return mark("process ended after \((.now - start) / .seconds(1)) s", pid) }
        }
        mark("process still there after \(seconds) s", pid)
    }

    func testDiagA_letGoAsTheApp() throws {
        let (model, pid) = try frozen()
        mark("A lock", pid)
        autoreleasepool { lock(.told, model) }
        watchProcess(pid, for: 20)
        kill(pid, SIGKILL)
        wait(1)
        _ = model
    }

    func testDiagB_callsOnTheFrozenPage() throws {
        let (model, pid) = try frozen()
        let view = model.page.view
        let steps: [(String, () -> Void)] = [
            ("mic none", { view.setMicrophoneCaptureState(.none) }),
            ("suspend all playback", { view.setAllMediaPlaybackSuspended(true) }),
            ("close presentations, pause", { view.closeAllMediaPresentations {}; view.pauseAllMediaPlayback() }),
            ("reload", { view.reload() }),
            ("stop, empty page", { view.stopLoading(); view.loadHTMLString("", baseURL: nil) }),
            ("other site", { view.load(URLRequest(url: URL(string: "http://127.0.0.1:59998")!)) }),
            ("off the screen", { view.removeFromSuperview() }),
            ("scheduling suspend", { view.configuration.preferences.inactiveSchedulingPolicy = .suspend }),
            ("app input muted", { try? AVAudioApplication.shared.setInputMuted(true) }),
            (
                "app session playback on",
                {
                    try? AVAudioSession.sharedInstance().setCategory(.playback)
                    try? AVAudioSession.sharedInstance().setActive(true)
                }
            ),
            ("app session off", { try? AVAudioSession.sharedInstance().setActive(false) }),
        ]
        for (name, act) in steps {
            mark("B \(name)", pid)
            act()
            wait(3)
        }
        mark("B end", pid)
        kill(pid, SIGKILL)
        wait(1)
        _ = model
    }

    /// After letting go: another capture that ends properly, the website data, the audio session.
    func testDiagC_afterLettingGo() throws {
        let (model, pid) = try frozen()
        mark("C lock", pid)
        autoreleasepool { lock(.told, model) }
        wait(4)
        mark("C second page records", pid)
        let other = try autoreleasepool { try talk(Self.dictating) }
        wait(1)
        mark("C second page: mic none", pid)
        other.page.view.setMicrophoneCaptureState(.none)
        wait(2)
        mark("C remove website data", pid)
        WKWebsiteDataStore.default().removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        wait(3)
        mark("C end", pid)
        kill(pid, SIGKILL)
        wait(1)
        _ = (model, other)
    }

    /// The old view stays held here on purpose. A new site may get a new process, and the old one its end.
    private func sentAway(_ name: String, _ go: (WKWebView) throws -> Void) throws {
        let (model, pid) = try frozen()
        let view = model.page.view
        (view.navigationDelegate, view.uiDelegate) = (nil, nil)
        mark("E \(name)", pid)
        try go(view)
        watchProcess(pid, for: 6)
        let now = (view.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
        mark("E \(name) end, the view has process \(now), shows \(view.url?.absoluteString.prefix(40) ?? "nothing")", pid)
        kill(pid, SIGKILL)
        wait(0.5)
        _ = model
    }
    func testDiagE1_file() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "empty.html")
        try Data("<p>".utf8).write(to: file)
        try sentAway("file") { $0.loadFileURL(file, allowingReadAccessTo: file) }
    }
    func testDiagE2_simulated() throws {
        try sentAway("simulated") {
            $0.loadSimulatedRequest(URLRequest(url: URL(string: "https://empty.invalid/")!), responseHTML: "<p>")
        }
    }
    func testDiagE3_blank() throws {
        try sentAway("blank") { $0.load(URLRequest(url: URL(string: "about:blank")!)) }
    }
    func testDiagE4_data() throws {
        try sentAway("data") { $0.load(URLRequest(url: URL(string: "data:text/html,x")!)) }
    }

    /// To compare: a page that answers.
    func testDiagA0_healthyPage() throws {
        let model = try autoreleasepool { try talk(Self.dictating) }
        shown = nil
        let pid = (model.page.view.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
        wait(1)
        mark("D lock", pid)
        autoreleasepool { lock(.told, model) }
        wait(4)
        mark("D end", pid)
        _ = model
    }

    func testLockingEndsVoiceModeTold() throws { try lockingEndsVoiceMode(.told) }
    func testLockingEndsVoiceModeSeen() throws { try lockingEndsVoiceMode(.seen) }
    func testLockingEndsVoiceModeAfterACall() throws { try lockingEndsVoiceMode(.afterACall) }
    private func lockingEndsVoiceMode(_ sign: Sign) throws {
        let model = try talk()
        let (page, view) = (model.page, model.page.view)
        let start = ContinuousClock.now
        lock(sign, model)
        try untilNot("microphone off") { view.microphoneCaptureState != .none }
        // WebKit itself tells of it after 3 s.
        XCTAssert(.now - start < .seconds(5))
        try untilNot("voice closed") { did(page) != "connected disconnected closed" }
        try untilNot("sounds closed") {
            run(page, "sounds.map((s) => s.state).join(' ')") != "closed closed"
        }
        // Without this iOS can stop the app before the page is done.
        XCTAssert(timesAsked == 1)
        // Unlocking starts nothing, and the chat is still the same page.
        isUnlocked = true
        model.phaseChanged(.active)
        XCTAssert(did(page) == "connected disconnected closed")
        XCTAssert(run(page, "document.body.innerText.trim()") == "The chat")
        XCTAssert(view.microphoneCaptureState == .none && page.view === view)
        XCTAssertFalse(watch.stoodStill(), watch.verdict)
    }

    func testTheMicrophoneGoesOffWhileTheMainQueueStandsTold() throws {
        try theMicrophoneGoesOffWhileTheMainQueueStands(.told)
    }
    func testTheMicrophoneGoesOffWhileTheMainQueueStandsSeen() throws {
        try theMicrophoneGoesOffWhileTheMainQueueStands(.seen)
    }
    func testTheMicrophoneGoesOffWhileTheMainQueueStandsAfterACall() throws {
        try theMicrophoneGoesOffWhileTheMainQueueStands(.afterACall)
    }
    private func theMicrophoneGoesOffWhileTheMainQueueStands(_ sign: Sign) throws {
        let model = try talk()
        let view = model.page.view
        watch.step("microphone off, queue held")
        holdingTheQueue({ self.lock(sign, model) }, while: { view.microphoneCaptureState != .none })
        XCTAssert(view.microphoneCaptureState == .none)
        // It was voice mode that ended, not the page.
        try untilNot("voice closed") { did(model.page) != "connected disconnected closed" }
        XCTAssert(model.page.view === view)
    }

    /// Nothing looks for the lock any more when nothing is recorded, spoken or asked.
    func testWithoutVoiceTheAppStopsLooking() throws {
        let model = try model("<p>The chat</p>")
        try stopsLooking(model)
        XCTAssert(looks > 0)
    }

    /// Behind, with nothing going on, until the app has stopped looking.
    private func stopsLooking(_ model: AppModel) throws {
        model.phaseChanged(.background)
        try untilNot("no more looks") {
            let before = looks
            turn(for: 0.3)
            return looks != before
        }
    }

    /// No sign of the lock comes any more.
    func testWhatStartsBehindTheLockGoesOffAudio() throws { try whatStartsBehindTheLockGoesOff("audio") }
    func testWhatStartsBehindTheLockGoesOffVideo() throws { try whatStartsBehindTheLockGoesOff("video") }
    private func whatStartsBehindTheLockGoesOff(_ kind: String) throws {
        let model = try model("<p>The chat</p>")
        let view = model.page.view
        try untilNot("page ready") { view.isLoading }
        try stopsLooking(model)
        watch.lock()
        isUnlocked = false
        try start(kind, in: model.page)
        try untilNot("late start off") { model.page.isRecording }
        XCTAssert(run(model.page, "String(track.muted || track.readyState == 'ended')") == "true")
        XCTAssert(model.page.view === view)
        XCTAssertFalse(watch.stoodStill(), watch.verdict)
    }

    private func start(_ kind: String, in page: PebblePage) throws {
        act(
            page,
            """
            window.did = [];
            navigator.mediaDevices.getUserMedia({ \(kind): true }).then((got) => {
              window.track = got.getTracks()[0];
              did.push("started");
            }); ''
            """)
        try untilNot("late start") { did(page) != "started" }
    }

    /// Then the phone is locked, and iOS does not tell.
    func testWhatStartsBehindWhileUnlockedIsWatchedAudio() throws {
        try whatStartsBehindWhileUnlockedIsWatched("audio")
    }
    func testWhatStartsBehindWhileUnlockedIsWatchedVideo() throws {
        try whatStartsBehindWhileUnlockedIsWatched("video")
    }
    private func whatStartsBehindWhileUnlockedIsWatched(_ kind: String) throws {
        let model = try model("<p>The chat</p>")
        let page = model.page
        try untilNot("page ready") { page.view.isLoading }
        state = .background
        try stopsLooking(model)
        try start(kind, in: page)
        try untilNot("recording") { !page.isRecording }
        watch.lock()
        isUnlocked = false
        try untilNot("off after the lock") { page.isRecording }
        XCTAssertFalse(watch.stoodStill(), watch.verdict)
    }

    private func isSeenAtTheLock(_ page: PebblePage) throws {
        try untilNot("100 looks") { looks < 100 }
        XCTAssert(run(page, "String(other.paused)") == "false")
        watch.lock()
        isUnlocked = false
        try untilNot("sound off") { run(page, "String(other.paused)") != "true" }
        XCTAssertFalse(watch.stoodStill(), watch.verdict)
    }

    /// WebKit calls them all paused.
    func testSoundBesideAPausedOneIsSeen() throws {
        let model = try model(Self.reading)
        try untilNot("page ready") { did(model.page) != "" }
        act(model.page, "reading.play(); reading.pause(); other.play(); ''")
        looks = 0
        model.phaseChanged(.background)
        try isSeenAtTheLock(model.page)
    }

    /// The page had no sound at any look, and plays one when the app asks for the last time.
    func testSoundAtTheLastLookIsSeen() throws {
        let silent = Self.reading.replacing("window.reading = sound();", with: "")
            .replacing("window.other = sound();", with: "")
        let model = try model(silent)
        let page = model.page
        try untilNot("page ready") { did(page) != "" }
        looks = 0
        onLook = { [unowned self] in
            guard looks == 31 else { return }
            page.view.evaluateJavaScript("window.other = sound(); other.play(); 1", completionHandler: nil)
            let soon = Date.now + 0.5
            while .now < soon { RunLoop.main.run(mode: .default, before: soon) }
        }
        model.phaseChanged(.background)
        try isSeenAtTheLock(page)
    }

    func testAnotherAppDoesNotEndVoiceMode() throws {
        let model = try talk()
        watch.lock()
        model.phaseChanged(.background)
        looks = 0
        try untilNot("100 looks") { looks < 100 }
        XCTAssert(did(model.page) == "connected")
        model.phaseChanged(.active)
        XCTAssert(did(model.page) == "connected")
        XCTAssert(model.page.view.microphoneCaptureState == .active)
        XCTAssertFalse(watch.stoodStill(), watch.verdict)
    }

    func testLockingEndsTheMicrophoneWithoutVoiceMode() throws {
        let model = try talk(Self.dictating)
        let view = model.page.view
        watch.lock()
        endVoice(model.page)
        // WebKit tells of it a moment later.
        try untilNot("microphone off") { view.microphoneCaptureState != .none }
        XCTAssert(model.page.view === view)
        XCTAssertFalse(watch.stoodStill(), watch.verdict)
    }

    /// Before any task of the logout has run.
    func testLoggingOutTurnsTheMicrophoneOffAtOnce() throws {
        let model = try talk()
        let view = model.page.view
        watch.step("microphone off, queue held")
        holdingTheQueue({ model.startLeaving() }, while: { view.microphoneCaptureState != .none })
        XCTAssert(view.microphoneCaptureState == .none)
        try untilNot("logged out") { model.isLeaving }
    }

    func testVoiceModeThatStaysGoesWithItsPage() throws {
        let model = try talk(Self.stuck)
        let view = model.page.view
        watch.lock()
        endVoice(model.page)
        XCTAssert(model.page.view !== view)
        // Without its document the old page has no sound and sends nothing.
        try untilNot("old page empty") { run(view, "typeof did") != "undefined" }
        XCTAssertFalse(watch.stoodStill(), watch.verdict)
    }

    /// A page whose script never ends answers nothing, also not that its microphone is off. On
    /// the screen as in the app, which does not change behind the lock.
    func testAFrozenPageGoesWithItsMicrophone() throws { try aFrozenPageGoes(queueHeld: false) }
    /// What waits in the queue may hold the old page. In CI it stayed until the queue went on. The app
    /// cannot change that, but it lets the page go in the same time.
    func testAFrozenPageIsLetGoWhileTheQueueIsHeld() throws { try aFrozenPageGoes(queueHeld: true) }
    private func aFrozenPageGoes(queueHeld: Bool) throws {
        // What is touched in here is let go at its end, or the test would keep the page.
        let (model, screen, computing) = try autoreleasepool {
            let model = try talk(Self.dictating)
            let view = model.page.view
            let window = try XCTUnwrap(view.window)
            shown = nil
            let screen = UIHostingController(rootView: WebView(view: view))
            window.addSubview(screen.view)
            screen.view.frame = window.bounds
            screen.view.layoutIfNeeded()
            try untilNot("page on the screen") { !view.isDescendant(of: screen.view) }
            return (model, screen, FrozenPage(view))
        }
        defer {
            computing.end()
            screen.view.removeFromSuperview()
        }
        weak let frozen = autoreleasepool { model.page.view }
        turn()
        let start = ContinuousClock.now
        watch.step("frozen page let go")
        let isShown: @MainActor () -> Bool = { frozen != nil && model.page.view === frozen }
        if queueHeld {
            holdingTheQueue(
                {
                    DispatchQueue.main.async { [view = model.page.view] in _ = view }
                    self.lock(.told, model)
                }, while: isShown)
        } else {
            autoreleasepool { lock(.told, model) }
            try untilNot("frozen page let go", isShown)
        }
        let letGo = ContinuousClock.now - start
        XCTAssertFalse(autoreleasepool(invoking: isShown))
        XCTAssert(letGo < .seconds(5), "\(letGo)")
        // Only the end of its process is sure to end its microphone. Nobody but WebKit ends it here.
        try untilNot("frozen page gone") { frozen != nil }
        let gone = ContinuousClock.now - start
        try untilNot("its process ended") { computing.isRunning }
        note("frozen page: let go after \(letGo), gone \(gone), its process \(ContinuousClock.now - start)")
        if !queueHeld { XCTAssert(gone < .seconds(5), "\(gone)") }
        XCTAssertFalse(watch.stoodStill(besidesThePage: true), watch.verdict)
    }

    /// Also if its sound comes only after the lock.
    func testLockingStopsReadingAloud() throws { try lockingStopsReadingAloud(comesLater: false) }
    func testLockingStopsReadingAloudThatComesLater() throws { try lockingStopsReadingAloud(comesLater: true) }
    private func lockingStopsReadingAloud(comesLater: Bool) throws {
        let model = try model(Self.reading)
        let page = model.page
        try untilNot("page ready") { did(page) != "" }
        let paused = "[reading, other].map((s) => s.paused).join(' ')"
        act(page, "load(); other.play(); \(comesLater ? "" : "speak();") ''")
        try untilNot("sound on") { run(page, paused) != "\(comesLater) false" }
        watch.lock()
        endVoice(page)
        if comesLater { act(page, "speak(); ''") }
        try untilNot("reading stopped") { did(page) != "stopped" }
        XCTAssert(run(page, paused) == "true true")
        XCTAssertFalse(watch.stoodStill(), watch.verdict)
    }

    /// Asked for by a shortcut, and the phone is locked before pebble is ready.
    func testLockingForgetsVoiceModeThatWaitsInTheApp() throws {
        try lockingForgetsVoiceModeThatWaits(inThePage: false)
    }
    func testLockingForgetsVoiceModeThatWaitsInThePage() throws {
        try lockingForgetsVoiceModeThatWaits(inThePage: true)
    }
    private func lockingForgetsVoiceModeThatWaits(inThePage: Bool) throws {
        let model = try model(
            """
            <body><div id="home-coord-composer-mount"><button class="composer-voice-btn"></button></div><script>
            window.did = [];
            document.querySelector("button").onclick = () => did.push("voice");
            window.TS_APP = { newChat: () => did.push("new") };
            </script></body>
            """)
        let page = model.page
        try untilNot("page ready") { did(page) != "" || page.view.isLoading }
        try model.openFromShortcut(.voice)
        try untilNot("action in the page") {
            guard inThePage else { return false }; return run(page, "String(window.pebbleAppAction)") != "1"
        }
        watch.lock()
        endVoice(page)
        XCTAssert(page.waiting == nil)
        // Ready now. What waited looks every 200 ms, so a newer action goes through after it.
        act(page, "window.TS_SHELL = {}; ''")
        page.perform(.newChat)
        try untilNot("newer action done") { did(page) == "" }
        try untilNot("nothing waits") { page.waiting != nil }
        XCTAssert(did(page) == "new")
        XCTAssertFalse(watch.stoodStill(), watch.verdict)
    }
}
