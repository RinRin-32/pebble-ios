import AVFoundation
import Foundation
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
    private var shown: WKWebView?

    isolated deinit {
        shown?.removeFromSuperview()
        UserDefaults.standard.removePersistentDomain(forName: name)
    }

    private static let voice: String = {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../tools/pebble/voice.js")
        return try! String(contentsOf: file.standardized, encoding: .utf8)
    }()

    /// Pebble's voice mode, with a server and a sound worklet that do nothing.
    private static let talking = """
        <body><p>The chat</p><script type="module">\(voice)
        window.did = [];
        window.sounds = [];
        const Sound = window.AudioContext;
        window.AudioContext = class extends Sound { constructor() { super(); sounds.push(this); } };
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
                return self?.isUnlocked ?? true
            }, second: { await Task.yield() })
        let model = AppModel(settings: settings, phone: phone)
        settings.use(address)
        model.page.trust(address)
        model.page.view.configuration.preferences.setValue(true, forKey: "mockCaptureDevicesEnabled")
        // WebKit gives a microphone only to a page in a window.
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        try #require(windows.first).addSubview(model.page.view)
        shown = model.page.view
        model.page.view.loadHTMLString(html, baseURL: address.url)
        return model
    }

    private func talk(_ html: String = talking) async throws -> AppModel {
        let model = try await model(html)
        try await untilNot { await did(model.page) != "connected" }
        try await untilNot { model.page.view.microphoneCaptureState != .active }
        return model
    }

    private struct TooSlow: Error {}
    private func untilNot(_ waits: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(25)
        while await waits() {
            guard .now < end else { throw TooSlow() }
            await Task.yield()
        }
    }

    private func did(_ page: PebblePage) async -> String? { await run(page, "did.join(' ')") }
    private func run(_ page: PebblePage, _ script: String) async -> String? {
        try? await page.view.evaluateJavaScript(script) as? String
    }

    /// It has to end: the simulator keeps the process otherwise.
    private func freeze(_ view: WKWebView) {
        view.evaluateJavaScript(
            "const end = Date.now() + 45000; while (Date.now() < end) {}; 1", completionHandler: nil)
    }

    private func lock() {
        isUnlocked = false
        NotificationCenter.default.post(
            name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
    }

    enum Sign: CaseIterable { case told, seen, afterACall }

    @Test(.timeLimit(.minutes(1)), arguments: Sign.allCases) func lockingEndsVoiceMode(_ sign: Sign) async throws {
        let trace = Trace()
        defer { trace.end() }
        trace.step("\(sign): voice mode starts")
        let model = try await model(Self.talking)
        let (page, view) = (model.page, model.page.view)
        func wait(_ step: String, _ waits: () async -> Bool) async throws {
            trace.step("\(sign): \(step)")
            try await untilNot {
                trace.page("asked, microphone \(view.microphoneCaptureState.rawValue)")
                let state = await run(
                    page,
                    "document.visibilityState + ' ' + (window.did || []).join(' ') + ' ' + (window.sounds || []).map((s) => s.state)"
                )
                trace.page("\(state ?? "no answer"), microphone \(view.microphoneCaptureState.rawValue)")
                return await waits()
            }
        }
        try await wait("connected") { await did(page) != "connected" }
        try await wait("microphone on") { view.microphoneCaptureState != .active }
        trace.step("\(sign): the sign is given")
        switch sign {
        case .told: lock()
        case .seen:
            model.phaseChanged(.background)
            isUnlocked = false
        case .afterACall:
            isUnlocked = false
            NotificationCenter.default.post(
                name: AVAudioSession.interruptionNotification, object: nil,
                userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue])
        }
        try await wait("voice mode closed") { await did(page) != "connected disconnected closed" }
        try await wait("microphone off") { view.microphoneCaptureState != .none }
        try await wait("sounds closed") { await run(page, "sounds.map((s) => s.state).join(' ')") != "closed closed" }
        trace.step("\(sign): unlocked")
        // Unlocking starts nothing, and the chat is still the same page.
        isUnlocked = true
        model.phaseChanged(.active)
        #expect(await did(page) == "connected disconnected closed")
        #expect(await run(page, "document.body.innerText.trim()") == "The chat")
        #expect(view.microphoneCaptureState == .none && page.view === view)
    }

    @Test(.timeLimit(.minutes(1))) func anotherAppDoesNotEndVoiceMode() async throws {
        let model = try await talk()
        model.phaseChanged(.background)
        looks = 0
        try await untilNot { looks < 20 }
        #expect(await did(model.page) == "connected")
        model.phaseChanged(.active)
        #expect(await did(model.page) == "connected")
        #expect(model.page.view.microphoneCaptureState == .active)
    }

    @Test(.timeLimit(.minutes(1))) func lockingEndsTheMicrophoneWithoutVoiceMode() async throws {
        let model = try await talk(Self.dictating)
        let view = model.page.view
        await model.page.endVoice()
        // WebKit tells of it a moment later.
        try await untilNot { view.microphoneCaptureState != .none }
        #expect(model.page.view === view)
    }

    @Test(.timeLimit(.minutes(1))) func voiceModeThatStaysGoesWithItsPage() async throws {
        let model = try await talk(Self.stuck)
        let view = model.page.view
        await model.page.endVoice()
        #expect(model.page.view !== view)
        // Without its document the old page has no sound and sends nothing.
        #expect(try await view.evaluateJavaScript("typeof did") as? String == "undefined")
    }

    /// A page whose script never ends answers nothing, also not that its sound is paused.
    @Test(.timeLimit(.minutes(1))) func aFrozenPageIsReplacedAndGoes() async throws {
        let model = try await talk(Self.dictating)
        weak let frozen = model.page.view
        freeze(model.page.view)
        let start = ContinuousClock.now
        await model.page.endVoice()
        #expect(.now - start < .seconds(20))
        shown?.removeFromSuperview()
        shown = nil
        // Nothing that still waits for its answer keeps it, so its microphone goes with it.
        try await untilNot { frozen != nil && .now - start < .seconds(30) }
        #expect(frozen == nil)
    }

    /// Also if its sound comes only after the lock.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func lockingStopsReadingAloud(comesLater: Bool) async throws {
        let model = try await model(Self.reading)
        let page = model.page
        try await untilNot { await did(page) != "" }
        let paused = "[reading, other].map((s) => s.paused).join(' ')"
        _ = await run(page, "load(); other.play(); \(comesLater ? "" : "speak();") ''")
        try await untilNot { await run(page, paused) != "\(comesLater) false" }
        await page.endVoice()
        if comesLater { _ = await run(page, "speak(); ''") }
        try await untilNot { await did(page) != "stopped" }
        #expect(await run(page, paused) == "true true")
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
        try await untilNot { await did(page) != "" || page.view.isLoading }
        try model.openFromShortcut(.voice)
        try await untilNot {
            guard inThePage else { return false }; return await run(page, "String(window.pebbleAppAction)") != "1"
        }
        await page.endVoice()
        #expect(page.waiting == nil)
        // Ready now. What waited looks every 200 ms, so a newer action goes through after it.
        _ = await run(page, "window.TS_SHELL = {}; ''")
        page.perform(.newChat)
        try await untilNot { await did(page) == "" }
        try await untilNot { page.waiting != nil }
        #expect(await did(page) == "new")
    }
}
