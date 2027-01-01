import AVFoundation
import Foundation
import SwiftUI
import Testing
import UIKit
import WebKit

@testable import Pebble

/// Locking the phone, with pebble's real voice mode and a microphone made up by WebKit.
@MainActor @Suite(.serialized) final class VoiceTests {
    private let (defaults, name) = testDefaults()
    private let address = try! ServerAddress("http://localhost:59999")
    private var isUnlocked = true
    private var looks = 0
    private var onLook: () -> Void = {}
    private var timesAsked = 0
    private var shown: WKWebView?
    /// Of this test alone: another suite must not get its lock.
    private let notices = NotificationCenter()
    private let watch = Watch()

    isolated deinit {
        watch.end()
        shown?.removeFromSuperview()
        UserDefaults.standard.removePersistentDomain(forName: name)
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
    private static let reading = """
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

    private func model(_ html: String) async throws -> AppModel {
        let settings = Settings(defaults: defaults)
        settings.shortcuts = true
        let phone = Phone(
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
        try #require(windows.first).addSubview(model.page.view)
        shown = model.page.view
        watch.view = model.page.view
        model.page.view.loadHTMLString(html, baseURL: address.url)
        return model
    }

    private func talk(_ html: String = talking) async throws -> AppModel {
        let model = try await model(html)
        try await untilNot("voice connected") { await did(model.page) != "connected" }
        try await untilNot("microphone on") { model.page.view.microphoneCaptureState != .active }
        return model
    }

    private struct TooSlow: Error { let verdict: String }
    private func untilNot(_ step: String, _ waits: () async -> Bool) async throws {
        watch.step(step)
        let end = ContinuousClock.now + .seconds(25)
        while await waits() {
            // Without a pause when the test's own time is up.
            guard .now < end else { throw TooSlow(verdict: watch.verdict) }
            watch.pausing(true)
            guard (try? await pause()) != nil else { throw TooSlow(verdict: watch.verdict) }
            watch.pausing(false)
        }
    }

    private func did(_ page: PebblePage, line: Int = #line) async -> String? {
        await run(page, "did.join(' ')", line: line)
    }
    private func run(_ page: PebblePage, _ script: String, line: Int = #line) async -> String? {
        try? await page.view.ask(script, line: line) as? String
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

    /// Holds the main queue, as seen in CI: the run loop goes on, but no task and nothing sent to the queue.
    private func holdTheQueue(while waits: () -> Bool) {
        let end = ContinuousClock.now + .seconds(8)
        // What the test itself touches is let go each time, or it would keep a page alive.
        while autoreleasepool(invoking: waits), .now < end {
            autoreleasepool { _ = RunLoop.main.run(mode: .default, before: .now + 0.05) }
        }
    }

    enum Sign: CaseIterable { case told, seen, afterACall }

    @Test(.timeLimit(.minutes(1)), arguments: Sign.allCases) func lockingEndsVoiceMode(_ sign: Sign) async throws {
        let model = try await talk()
        let (page, view) = (model.page, model.page.view)
        let start = ContinuousClock.now
        lock(sign, model)
        try await untilNot("microphone off") { view.microphoneCaptureState != .none }
        // WebKit itself tells of it after 3 s.
        #expect(.now - start < .seconds(5))
        try await untilNot("voice closed") { await did(page) != "connected disconnected closed" }
        try await untilNot("sounds closed") {
            await run(page, "sounds.map((s) => s.state).join(' ')") != "closed closed"
        }
        // Without this iOS can stop the app before the page is done.
        #expect(timesAsked == 1)
        // Unlocking starts nothing, and the chat is still the same page.
        isUnlocked = true
        model.phaseChanged(.active)
        #expect(await did(page) == "connected disconnected closed")
        #expect(await run(page, "document.body.innerText.trim()") == "The chat")
        #expect(view.microphoneCaptureState == .none && page.view === view)
        #expect(!watch.stoodStill(), "\(watch.verdict)")
    }

    @Test(.timeLimit(.minutes(1)), arguments: Sign.allCases)
    func theMicrophoneGoesOffWhileTheMainQueueStands(_ sign: Sign) async throws {
        let model = try await talk()
        let view = model.page.view
        lock(sign, model)
        watch.step("microphone off, queue held")
        holdTheQueue { view.microphoneCaptureState != .none }
        #expect(view.microphoneCaptureState == .none)
        // It was voice mode that ended, not the page.
        try await untilNot("voice closed") { await did(model.page) != "connected disconnected closed" }
        #expect(model.page.view === view)
    }

    /// Nothing looks for the lock any more when nothing is recorded, spoken or asked.
    @Test(.timeLimit(.minutes(1))) func withoutVoiceTheAppStopsLooking() async throws {
        let model = try await model("<p>The chat</p>")
        try await stopsLooking(model)
        #expect(looks > 0)
    }

    /// Behind, with nothing going on, until the app has stopped looking.
    private func stopsLooking(_ model: AppModel) async throws {
        model.phaseChanged(.background)
        try await untilNot("no more looks") {
            let before = looks
            for _ in 0..<20 { try? await pause() }
            return looks != before
        }
    }

    /// No sign of the lock comes any more.
    @Test(.timeLimit(.minutes(1)), arguments: ["audio", "video"])
    func whatStartsBehindTheLockGoesOff(_ kind: String) async throws {
        let model = try await model("<p>The chat</p>")
        let view = model.page.view
        try await untilNot("page ready") { view.isLoading }
        try await stopsLooking(model)
        watch.lock()
        isUnlocked = false
        _ = await run(
            model.page,
            """
            window.did = [];
            navigator.mediaDevices.getUserMedia({ \(kind): true }).then((got) => {
              window.track = got.getTracks()[0];
              did.push("started");
            }); ''
            """)
        try await untilNot("late start") { await did(model.page) != "started" }
        try await untilNot("late start off") { model.page.isRecording }
        #expect(await run(model.page, "String(track.muted || track.readyState == 'ended')") == "true")
        #expect(model.page.view === view)
        #expect(!watch.stoodStill(), "\(watch.verdict)")
    }

    private func isSeenAtTheLock(_ page: PebblePage) async throws {
        try await untilNot("100 looks") { looks < 100 }
        #expect(await run(page, "String(other.paused)") == "false")
        watch.lock()
        isUnlocked = false
        try await untilNot("sound off") { await run(page, "String(other.paused)") != "true" }
        #expect(!watch.stoodStill(), "\(watch.verdict)")
    }

    /// WebKit calls them all paused.
    @Test(.timeLimit(.minutes(1))) func soundBesideAPausedOneIsSeen() async throws {
        let model = try await model(Self.reading)
        try await untilNot("page ready") { await did(model.page) != "" }
        _ = await run(model.page, "reading.play(); reading.pause(); other.play(); ''")
        looks = 0
        model.phaseChanged(.background)
        try await isSeenAtTheLock(model.page)
    }

    /// The page had no sound at any look, and plays one when the app asks for the last time.
    @Test(.timeLimit(.minutes(1))) func soundAtTheLastLookIsSeen() async throws {
        let silent = Self.reading.replacing("window.reading = sound();", with: "")
            .replacing("window.other = sound();", with: "")
        let model = try await model(silent)
        let page = model.page
        try await untilNot("page ready") { await did(page) != "" }
        looks = 0
        onLook = { [unowned self] in
            guard looks == 31 else { return }
            page.view.evaluateJavaScript("window.other = sound(); other.play(); 1", completionHandler: nil)
            let soon = Date.now + 0.5
            while .now < soon { RunLoop.main.run(mode: .default, before: soon) }
        }
        model.phaseChanged(.background)
        try await isSeenAtTheLock(page)
    }

    @Test(.timeLimit(.minutes(1))) func anotherAppDoesNotEndVoiceMode() async throws {
        let model = try await talk()
        watch.lock()
        model.phaseChanged(.background)
        looks = 0
        try await untilNot("100 looks") { looks < 100 }
        #expect(await did(model.page) == "connected")
        model.phaseChanged(.active)
        #expect(await did(model.page) == "connected")
        #expect(model.page.view.microphoneCaptureState == .active)
        #expect(!watch.stoodStill(), "\(watch.verdict)")
    }

    @Test(.timeLimit(.minutes(1))) func lockingEndsTheMicrophoneWithoutVoiceMode() async throws {
        let model = try await talk(Self.dictating)
        let view = model.page.view
        watch.lock()
        await model.page.endedVoice()
        // WebKit tells of it a moment later.
        try await untilNot("microphone off") { view.microphoneCaptureState != .none }
        #expect(model.page.view === view)
        #expect(!watch.stoodStill(), "\(watch.verdict)")
    }

    @Test(.timeLimit(.minutes(1))) func voiceModeThatStaysGoesWithItsPage() async throws {
        let model = try await talk(Self.stuck)
        let view = model.page.view
        watch.lock()
        await model.page.endedVoice()
        #expect(model.page.view !== view)
        // Without its document the old page has no sound and sends nothing.
        try await untilNot("old page empty") { (try? await view.ask("typeof did")) as? String != "undefined" }
        #expect(!watch.stoodStill(), "\(watch.verdict)")
    }

    /// A page whose script never ends answers nothing, also not that its microphone is off. On
    /// the screen as in the app, which does not change behind the lock.
    @Test(.timeLimit(.minutes(1))) func aFrozenPageGoesWithItsMicrophone() async throws {
        let model = try await talk(Self.dictating)
        weak let frozen = model.page.view
        let window = try #require(model.page.view.window)
        shown = nil
        let screen = UIHostingController(rootView: WebView(view: model.page.view))
        window.addSubview(screen.view)
        defer { screen.view.removeFromSuperview() }
        screen.view.frame = window.bounds
        screen.view.layoutIfNeeded()
        try await untilNot("page on the screen") { frozen?.isDescendant(of: screen.view) != true }
        let computing = autoreleasepool { FrozenPage(model.page.view) }
        defer { computing.end() }
        try await pause()
        let start = ContinuousClock.now
        autoreleasepool { lock(.told, model) }
        watch.step("frozen page gone, queue held")
        holdTheQueue { frozen != nil }
        #expect(frozen == nil)
        #expect(.now - start < .seconds(5))
        #expect(!watch.stoodStill(besidesThePage: true), "\(watch.verdict)")
    }

    /// Also if its sound comes only after the lock.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func lockingStopsReadingAloud(comesLater: Bool) async throws {
        let model = try await model(Self.reading)
        let page = model.page
        try await untilNot("page ready") { await did(page) != "" }
        let paused = "[reading, other].map((s) => s.paused).join(' ')"
        _ = await run(page, "load(); other.play(); \(comesLater ? "" : "speak();") ''")
        try await untilNot("sound on") { await run(page, paused) != "\(comesLater) false" }
        watch.lock()
        await page.endedVoice()
        if comesLater { _ = await run(page, "speak(); ''") }
        try await untilNot("reading stopped") { await did(page) != "stopped" }
        #expect(await run(page, paused) == "true true")
        #expect(!watch.stoodStill(), "\(watch.verdict)")
    }

    /// Asked for by a shortcut, and the phone is locked before pebble is ready.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func lockingForgetsVoiceModeThatWaits(inThePage: Bool) async throws {
        let model = try await model(
            """
            <body><div id="home-coord-composer-mount"><button class="composer-voice-btn"></button></div><script>
            window.did = [];
            document.querySelector("button").onclick = () => did.push("voice");
            window.TS_APP = { newChat: () => did.push("new") };
            </script></body>
            """)
        let page = model.page
        try await untilNot("page ready") { await did(page) != "" || page.view.isLoading }
        try model.openFromShortcut(.voice)
        try await untilNot("action in the page") {
            guard inThePage else { return false }; return await run(page, "String(window.pebbleAppAction)") != "1"
        }
        watch.lock()
        await page.endedVoice()
        #expect(page.waiting == nil)
        // Ready now. What waited looks every 200 ms, so a newer action goes through after it.
        _ = await run(page, "window.TS_SHELL = {}; ''")
        page.perform(.newChat)
        try await untilNot("newer action done") { await did(page) == "" }
        try await untilNot("nothing waits") { page.waiting != nil }
        #expect(await did(page) == "new")
        #expect(!watch.stoodStill(), "\(watch.verdict)")
    }
}

extension PebblePage {
    fileprivate func endedVoice() async {
        #expect(await answered("endVoice") { endVoice($0) })
    }
}
