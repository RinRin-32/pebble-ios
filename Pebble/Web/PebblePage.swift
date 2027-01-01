import AVFoundation
import Observation
import UIKit
import WebKit
import os

/// Pebble's own web UI and what the app adds to it.
@MainActor @Observable
final class PebblePage: NSObject {
    /// A page pebble opened in a new window, shown on top.
    struct Popup: Identifiable {
        let view: WKWebView
        var id: ObjectIdentifier { ObjectIdentifier(view) }
    }
    struct SavedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    /// What a shortcut wants from pebble's page.
    enum Action: Equatable { case newChat, voice, open(Chat) }

    private(set) var problem: ConnectionCheck?
    /// False while pebble's own settings, where "App settings" is, cannot be reached.
    private(set) var hasMenu = true
    /// "light", "dark", or empty to follow iOS.
    private(set) var theme = ""
    var popup: Popup? {
        didSet {
            // However it was closed: a sign-in given up half way is over.
            guard let old = oldValue?.view, old !== popup?.view else { return }
            rules[ObjectIdentifier(old)] = nil
            checkForFraudIfNeeded()
        }
    }
    var savedFile: SavedFile?

    /// Logging out did not work, so nothing may use the login that is still there.
    private(set) var couldNotLogOut = false
    /// Another one after a logout from a page that hung.
    private(set) var view: WKWebView
    @ObservationIgnored var openSettings: () -> Void = {}
    /// The login cookie came, went or was renewed.
    @ObservationIgnored var loginChanged: () -> Void = {}
    /// Somebody asked for the login and got no answer in time. Now it is known, and the same as before, which may be none.
    @ObservationIgnored var loginFound: () -> Void = {}
    @ObservationIgnored var openOutside: (URL) -> Void = { UIApplication.shared.open($0) }
    @ObservationIgnored var isLocked: () -> Bool = { false }
    /// A call ended while the phone is locked.
    @ObservationIgnored var endedLocked: () -> Void = {}
    /// The microphone or the camera went on, with the phone unlocked.
    @ObservationIgnored var captureBegan: () -> Void = {}
    @ObservationIgnored private var address: ServerAddress?
    @ObservationIgnored private var rules: [ObjectIdentifier: NavigationRules] = [:]
    @ObservationIgnored private var lastLogin: String?
    /// Somebody asked for the login and got no answer.
    @ObservationIgnored private(set) var missedLogin = false
    @ObservationIgnored private var lateLogin: (login: String?, time: ContinuousClock.Instant)?
    /// How often WebKit was asked for the login, and the newest question with an answer.
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var known = 0
    /// Questions without an answer in time, since the last answer.
    @ObservationIgnored private var unanswered = 0
    /// Goes up with a logout and a new address.
    @ObservationIgnored private var visit = 0
    /// The number of the app's own look that still runs, and how many there were.
    @ObservationIgnored private var looking: Int?
    @ObservationIgnored private var looks = 0
    @ObservationIgnored private var isForgetting: Bool
    /// A logout began, perhaps while an earlier one is still being finished.
    @ObservationIgnored private var hasToForget = false
    @ObservationIgnored private let data: any WebData
    @ObservationIgnored private let limit: Limit
    @ObservationIgnored private let removal: LoginRemoval
    @ObservationIgnored private(set) var waiting: Action?
    @ObservationIgnored private var waitingSince = ContinuousClock.now
    /// Tells a script in the page that a newer action has come.
    @ObservationIgnored private var actionNumber = 0
    @ObservationIgnored private var capture: [NSKeyValueObservation] = []
    @ObservationIgnored private var downloads: [ObjectIdentifier: URL] = [:]
    private static let downloadFolder = FileManager.default.temporaryDirectory.appending(path: "Downloads")
    private static let log = Logger(subsystem: "io.github.rinrin32.pebble.ios", category: "page")
    private static let world = WKContentWorld.world(name: "pebble-app")

    init(defaults: UserDefaults = .standard, data: any WebData = WebKitData(), limit: Limit = Limit()) {
        (self.data, self.limit) = (data, limit)
        removal = LoginRemoval(data: data, limit: limit, defaults: defaults)
        isForgetting = removal.isPending
        view = Self.newView()
        super.init()
        // What an earlier run saved was shared or dropped by now.
        try? FileManager.default.removeItem(at: Self.downloadFolder)
        view.configuration.websiteDataStore.httpCookieStore.add(self)
        use(view)
        NotificationCenter.default.addObserver(
            self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification, object: nil)
    }

    /// WebKit would take a later page at the same place in memory for this one, and tell it nothing.
    isolated deinit { view.configuration.websiteDataStore.httpCookieStore.remove(self) }

    private static func newView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = "pebble-ios/\(Bundle.main.version)"
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isFraudulentWebsiteWarningEnabled = false
        // Voice mode speaks some time after the tap that started it.
        config.mediaTypesRequiringUserActionForPlayback = []
        for name in ["page", "feel"] {
            config.userContentController.addUserScript(
                WKUserScript(source: script(name), injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
        }
        return WKWebView(frame: .zero, configuration: config)
    }

    private func use(_ view: WKWebView) {
        view.configuration.userContentController.add(
            Messages(page: self), contentWorld: Self.world, name: "pebbleApp")
        prepare(view)
        // Pebble places itself around the notch, the keyboard and the home bar.
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.bounces = false
        view.isOpaque = false
        view.backgroundColor = UIColor(named: "Background")
        // The page asks for this itself, but only newer iOS versions allow it in apps.
        let microphone = view.observe(\.microphoneCaptureState) { [weak self] view, _ in
            MainActor.assumeIsolated {
                UIApplication.shared.isIdleTimerDisabled = view.microphoneCaptureState == .active
                self?.captureChanged(view.microphoneCaptureState)
            }
        }
        let camera = view.observe(\.cameraCaptureState) { [weak self] view, _ in
            MainActor.assumeIsolated { self?.captureChanged(view.cameraCaptureState) }
        }
        capture = [microphone, camera]
    }

    /// Also what starts only after the lock goes off again.
    private func captureChanged(_ state: WKMediaCaptureState) {
        guard state == .active else { return }
        if isLocked() { endedLocked() } else { captureBegan() }
    }

    /// A page that hangs would stay on the screen, so it goes together with its view.
    private func replaceView() {
        view.configuration.userContentController.removeAllScriptMessageHandlers()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.removeFromSuperview()
        view = Self.newView()
        use(view)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Does it now, or as soon as the page is there and the person is logged in.
    func perform(_ action: Action) {
        // Pressed twice: once is enough.
        guard action != waiting || isStale else { return }
        (waiting, waitingSince) = (action, .now)
        actionNumber += 1
        popup = nil
        performWaiting()
    }

    /// Nobody expects voice mode to start long after it was asked for.
    private var isStale: Bool { .now - waitingSince > Self.patience }
    private static let patience = Duration.seconds(90)

    private func performWaiting() {
        guard let action = waiting, !isStale, !view.isLoading, address?.contains(view.url) == true else { return }
        let number = actionNumber
        let left = Self.patience - (.now - waitingSince)
        var arguments: [String: Any] = [
            "action": "", "id": "", "node": "", "number": number, "milliseconds": left / .milliseconds(1),
        ]
        switch action {
        case .newChat: arguments["action"] = "new"
        case .voice: arguments["action"] = "voice"
        case .open(let chat):
            arguments.merge(["action": "open", "id": chat.id, "node": chat.node]) { $1 }
        }
        Task {
            // A newer one may have come before this begins.
            guard actionNumber == number, waiting != nil else { return }
            // An error means that the page went away: the next one tries again.
            let done = try? await view.callAsyncJavaScript(
                Self.actionScript, arguments: arguments, in: nil, contentWorld: .page)
            if done != nil, actionNumber == number { waiting = nil }
        }
    }

    private static func script(_ name: String) -> String {
        try! String(contentsOf: Bundle.main.url(forResource: name, withExtension: "js")!, encoding: .utf8)
    }
    static let actionScript = script("action")
    private static let endVoiceScript = script("endvoice")

    private func prepare(_ view: WKWebView) {
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsLinkPreview = false
        #if DEBUG
            view.isInspectable = true
        #endif
    }

    // MARK: Loading

    func load(_ address: ServerAddress) {
        guard !isForgetting, !couldNotLogOut else { return }
        trust(address)
        view.load(URLRequest(url: address.url))
    }

    /// From now on this address is pebble, and no other.
    func trust(_ address: ServerAddress) {
        if self.address != nil, self.address != address {
            leaveLogin()
            lastLogin = nil
        }
        self.address = address
        rules = [ObjectIdentifier(view): NavigationRules(address: address)]
        checkForFraudIfNeeded()
        problem = nil
        hasMenu = true
    }

    /// Until iOS has checked a page for fraud, its dialogs wait, and with them the page. On
    /// iOS 27 that can be for ever. So not for pebble itself, only while signing in elsewhere.
    private func checkForFraudIfNeeded() {
        view.configuration.preferences.isFraudulentWebsiteWarningEnabled = rules.values.contains(where: \.isSigningIn)
    }

    func reload() {
        if let address { load(address) }
    }

    /// Whether an earlier logout still has to be finished. Until then there is no login.
    var hasToFinishLogout: Bool { removal.isPending }

    /// At the start, before the first page. False if WebKit does not answer.
    func finishLogout() async -> Bool {
        couldNotLogOut = await !removal.finishEarlier()
        isForgetting = hasToForget
        return !couldNotLogOut
    }

    /// What needs no answer: nobody gets the login any more, its removal is noted for the next start,
    /// and microphone, camera and sound end. `forget` has to follow.
    func startForgetting() {
        guard let address else { return }
        (isForgetting, hasToForget) = (true, true)
        leaveLogin()
        removal.note(address)
        popup?.view.setMicrophoneCaptureState(.none, completionHandler: nil)
        popup?.view.setCameraCaptureState(.none, completionHandler: nil)
        endVoice()
    }

    /// Removes the login and everything else pebble's pages stored here. False if WebKit
    /// does not answer: then the login may still be there, and the app does not use it.
    func forget() async -> Bool {
        guard let address else { return true }
        isForgetting = true
        leaveLogin()
        waiting = nil
        defer { (isForgetting, hasToForget) = (false, false) }
        couldNotLogOut = await !removal.begin(address)
        // Also without an answer: the old chat and its microphone end.
        if let popup { _ = await end(popup.view) }
        popup = nil
        if await !end(view) { replaceView() }
        try? FileManager.default.removeItem(at: Self.downloadFolder)
        guard !couldNotLogOut else { return false }
        _ = await limit.atMost(.seconds(5), "Removing the data") { [data] in await data.removeAll() }
        await removal.finish(address)
        lastLogin = nil
        return true
    }

    /// Turns microphone and camera off and replaces the page with an empty one. False if it hangs.
    private func end(_ view: WKWebView) async -> Bool {
        await endCapture(view)
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
        let (loaded, done) = AsyncStream<Void>.makeStream()
        let watch = view.observe(\.isLoading, options: .initial) { view, _ in
            MainActor.assumeIsolated { if !view.isLoading { done.yield() } }
        }
        defer { watch.invalidate() }
        return await limit.atMost(.seconds(5), "Ending the page") { for await _ in loaded { break } }
    }

    private func endCapture(_ view: WKWebView) async {
        await ask(view, .seconds(2), "Ending microphone and camera") { view, done in
            view.setMicrophoneCaptureState(.none) { [weak view] in
                guard let view else { return done() }
                view.setCameraCaptureState(.none, completionHandler: done)
            }
        }
    }

    /// Whether the page answered in time. One that hangs is not kept by the question: it
    /// could go on with its microphone.
    @discardableResult private func ask(
        _ view: WKWebView, _ time: DispatchTimeInterval, _ name: String,
        _ question: @escaping @MainActor (WKWebView, @escaping @MainActor @Sendable () -> Void) -> Void
    ) async -> Bool {
        let (answered, done) = AsyncStream<Void>.makeStream()
        question(view) { done.yield() }
        return await limit.atMost(time, name) { for await _ in answered { break } }
    }

    var isRecording: Bool { view.microphoneCaptureState != .none || view.cameraCaptureState != .none }

    /// Tells it if the page or its window has any sound, also a paused one: WebKit says "paused"
    /// for all of them if one is, also while another one plays.
    func ifSound(_ tell: @escaping () -> Void) {
        for view in [view, popup?.view].compactMap(\.self) {
            view.requestMediaPlaybackState { if $0 != .none { tell() } }
        }
    }

    /// The phone was locked: nothing is recorded or spoken any more. The chat stays as it is.
    /// All of it is told to WebKit at once, and nothing here waits for the main queue.
    func endVoice(_ done: @escaping () -> Void = {}) {
        if waiting == .voice {
            waiting = nil
            // Also when it already waits in the page.
            actionNumber += 1
        }
        let (view, wasOn) = (view, isRecording)
        let ending = Ending { [weak self, weak view] missing in
            for step in missing { Self.log.error("Ending \(step.rawValue, privacy: .public) took too long") }
            // A page that hangs, or a newer pebble with another button.
            if let view, wasOn, !missing.isSubset(of: [.sound]) { self?.openAgain(insteadOf: view) }
            done()
        }
        view.setMicrophoneCaptureState(.none) { ending.did(.microphone) }
        view.setCameraCaptureState(.none) { ending.did(.camera) }
        // An error means that the page went away, and voice mode with it.
        view.callAsyncJavaScript(
            Self.endVoiceScript, arguments: ["number": actionNumber], in: nil, in: .page
        ) { _ in ending.did(.voiceMode) }
        // Anything else that plays, also if pebble's buttons have changed.
        popup?.view.pauseAllMediaPlayback(completionHandler: nil)
        view.pauseAllMediaPlayback { ending.did(.sound) }
    }

    /// The same chat in a new page. The old one goes at once: one that hangs would go on recording.
    private func openAgain(insteadOf old: WKWebView) {
        // Meanwhile a logout may have begun.
        guard old === view, !isForgetting, let address else { return }
        let url = old.url
        old.stopLoading()
        old.loadHTMLString("", baseURL: nil)
        replaceView()
        trust(address)
        view.load(URLRequest(url: url ?? address.url))
    }

    /// The app is in front again, or a call ended.
    func wake() {
        if problem != nil { return reload() }
        // Voice mode starts its audio again on this event, and streams that
        // are still open ignore it.
        view.evaluateJavaScript(
            "document.hidden || document.dispatchEvent(new Event('visibilitychange'))", in: nil, in: Self.world)
    }

    @objc nonisolated private func interrupted(_ note: Notification) {
        let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        guard type == AVAudioSession.InterruptionType.ended.rawValue else { return }
        onMainLoop { [self] in if isLocked() { endedLocked() } else { wake() } }
    }

    // MARK: Login

    /// The `Cookie` header for `address`: pebble's login and nothing else. Nil also if WebKit does
    /// not say in time. Then `missedLogin` is set, and `loginChanged` or `loginFound` comes later.
    func login(for address: ServerAddress) async -> String? {
        let isOurs = address == self.address
        if isOurs, let lateLogin, .now - lateLogin.time < .seconds(10) { return lateLogin.login }
        guard let reading = await readLogin(for: address, isMissed: isOurs) else { return nil }
        guard isOurs else { return reading.login }
        // The first answer after the start of the app is no change for who asks.
        learn(reading, tells: known > 0)
        return lastLogin
    }

    var hasLogin: Bool { lastLogin != nil }

    /// Which login WebKit had when it was asked for the `number`th time.
    private struct Reading { let login: String?, number: Int }

    /// Nil without an answer in time, which does not mean that there is no login. What comes late
    /// is used then, unless a logout or a new address began meanwhile.
    private func readLogin(for address: ServerAddress, isMissed: Bool) async -> Reading? {
        guard !isForgetting, !couldNotLogOut else { return nil }
        asked += 1
        let (number, visit) = (asked, visit)
        let work = Task { await data.allCookies() }
        func reading(_ cookies: [HTTPCookie]) -> Reading {
            Reading(login: cookies.first(where: address.isLogin).map { "\($0.name)=\($0.value)" }, number: number)
        }
        if await limit.atMost(.seconds(10), "Reading the login", { _ = await work.value }) {
            let cookies = await work.value
            unanswered = 0
            return visit == self.visit ? reading(cookies) : nil
        }
        unanswered += 1
        guard visit == self.visit, address == self.address else { return nil }
        if isMissed { missedLogin = true }
        Task { [weak self] in
            let late = reading(await work.value)
            guard let self else { return }
            unanswered = 0
            guard visit == self.visit, late.number > known else { return }
            learn(late)
            // Who hears of it asks for it, and must not wait for WebKit again.
            lateLogin = (late.login, .now)
        }
        return nil
    }

    private func learn(_ reading: Reading, tells: Bool = true) {
        guard reading.number > known else { return }
        let (isNew, wasMissed) = (reading.login != lastLogin, missedLogin)
        (known, lastLogin, missedLogin, lateLogin) = (reading.number, reading.login, false, nil)
        if isNew, tells { loginChanged() } else if wasMissed { loginFound() }
    }

    /// A logout or another address: no answer from before counts any more.
    private func leaveLogin() {
        visit += 1
        (lateLogin, missedLogin) = (nil, false)
    }

    private func lookOnce() async {
        guard let address, let reading = await readLogin(for: address, isMissed: false) else { return }
        learn(reading)
    }

    /// WebKit tells of no changed cookie any more after a page on the screen made a sound, until the
    /// app starts again. So the app in front also looks itself, one look at a time.
    /// `anew` also if the last one has no answer yet, and if WebKit seems to answer nothing: one lost
    /// answer does not end the looking, and one that hangs does not get more and more questions.
    func lookForLogin(anew: Bool = false) {
        guard anew || (looking == nil && unanswered < 2), !isForgetting, !couldNotLogOut else { return }
        looks += 1
        let mine = looks
        looking = mine
        Task {
            await lookOnce()
            if looking == mine { looking = nil }
        }
    }

    private func isPebble(_ frame: WKFrameInfo) -> Bool {
        let origin = frame.securityOrigin
        return frame.isMainFrame
            && address?.contains(scheme: origin.protocol, host: origin.host, port: origin.port) == true
    }

    private func fail(_ error: any Error) {
        let error = error as NSError
        // Cancelled by a newer load, or turned into a download.
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain" && error.code == 102 { return }
        guard let address else { return }
        problem = ConnectionCheck(error, address: address, tailscaleOn: Tailscale.isOn)
    }
}

extension PebblePage: WKHTTPCookieStoreObserver {
    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        lateLogin = nil
        Task { await lookOnce() }
    }
}

/// What WebKit was told to end when the phone locked. Tells once what had no answer after 2 s.
@MainActor private final class Ending {
    enum Step: String, CaseIterable { case microphone, camera, voiceMode = "voice mode", sound }
    private var missing = Set(Step.allCases)
    private var timer: Timer?
    private let tell: (Set<Step>) -> Void

    init(_ tell: @escaping (Set<Step>) -> Void) {
        self.tell = tell
        let timer = Timer(timeInterval: 2, repeats: false) { [self] _ in MainActor.assumeIsolated { finish() } }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func did(_ step: Step) {
        missing.remove(step)
        if missing.isEmpty { finish() }
    }

    private func finish() {
        guard let timer else { return }
        timer.invalidate()
        self.timer = nil
        tell(missing)
    }
}

/// On the main thread, also while its queue stands still.
func onMainLoop(_ action: @escaping @MainActor @Sendable () -> Void) {
    RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated(action) }
    CFRunLoopWakeUp(CFRunLoopGetMain())
}

/// WebKit keeps what gets the messages. The page itself would then never go away, nor its web process.
@MainActor private final class Messages: NSObject, WKScriptMessageHandler {
    private weak var page: PebblePage?
    init(page: PebblePage) { self.page = page }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        page?.receive(message)
    }
}

extension PebblePage {
    fileprivate func receive(_ message: WKScriptMessage) {
        guard message.webView === view, isPebble(message.frameInfo), let body = message.body as? [String: Any]
        else { return }
        if body["settings"] as? Bool == true { openSettings() }
        if let menu = body["menu"] as? Bool { hasMenu = menu }
        if let theme = body["theme"] as? String { self.theme = theme }
    }
}

extension PebblePage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // A closed window has no say any more.
        guard let address, webView === view || webView === popup?.view else { return .cancel }
        let url = action.request.url
        let frame: NavigationRules.Frame = action.targetFrame.map { $0.isMainFrame ? .main : .inner } ?? .newWindow
        let decision = rules[ObjectIdentifier(webView), default: NavigationRules(address: address)].decide(
            url, in: frame, clicked: action.navigationType == .linkActivated,
            isGet: action.request.httpMethod == "GET")
        checkForFraudIfNeeded()
        switch decision {
        case .allow: return action.shouldPerformDownload ? .download : .allow
        case .loadAgain:
            let request = action.request
            Task { webView.load(request) }
            return .cancel
        case .openOutside:
            if let url { openOutside(url) }
            return .cancel
        case .cancel: return .cancel
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async
        -> WKNavigationResponsePolicy
    {
        let http = response.response as? HTTPURLResponse
        if response.isForMainFrame, webView === view, let http, (500...599).contains(http.statusCode) {
            problem = .serverDown
            return .cancel
        }
        let isFile = http?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment")
        return isFile == true || !response.canShowMIMEType ? .download : .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === view else { return }
        // Another site during a login: only the app's own button leads back.
        if address?.contains(webView.url) != true { hasMenu = false }
        performWaiting()
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
        if webView === view { fail(error) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        if webView === view { fail(error) }
    }

    /// iOS took the page's memory, usually in the background.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === view { reload() } else { popup = nil }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }
}

extension PebblePage: WKUIDelegate {
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let address, let url = action.request.url else { return nil }
        guard address.contains(url) else {
            var rules = NavigationRules(address: address)
            if rules.decide(url, in: .main, clicked: true) == .openOutside { openOutside(url) }
            return nil
        }
        let new = WKWebView(frame: .zero, configuration: configuration)
        prepare(new)
        rules[ObjectIdentifier(new)] = NavigationRules(address: address)
        popup = Popup(view: new)
        return new
    }

    func webViewDidClose(_ webView: WKWebView) {
        if popup?.view === webView { popup = nil }
    }

    /// Microphone and camera for pebble's own page only. iOS still asks once.
    func webView(
        _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
        initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        webView === view && isPebble(frame) ? .grant : .deny
    }

    func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo
    ) async {
        guard isPebble(frame) else { return }
        _ = await ask(webView, message, cancel: false)
    }

    func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo
    ) async -> Bool {
        guard isPebble(frame) else { return false }
        return await ask(webView, message) != nil
    }

    func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
        initiatedByFrame frame: WKFrameInfo
    ) async -> String? {
        guard isPebble(frame) else { return nil }
        return await ask(webView, prompt, text: defaultText ?? "")
    }

    /// Nil means Cancel, or that nothing could be shown.
    private func ask(_ webView: WKWebView, _ message: String, cancel: Bool = true, text: String? = nil) async -> String?
    {
        guard var top = webView.window?.rootViewController else {
            Self.log.error("Question: no window")
            return nil
        }
        while let next = top.presentedViewController { top = next }
        // UIKit would drop the question, and the page would wait for ever.
        guard !top.isBeingDismissed, !(top is UIAlertController) else {
            Self.log.error("Question: another one is in the way")
            return nil
        }
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            if let text { alert.addTextField { $0.text = text } }
            if cancel {
                alert.addAction(
                    UIAlertAction(title: "Cancel", style: .cancel) { _ in continuation.resume(returning: nil) })
            }
            alert.addAction(
                UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
                    continuation.resume(returning: alert?.textFields?.first?.text ?? "")
                })
            Self.log.notice("Question: showing")
            top.present(alert, animated: true) { Self.log.notice("Question: shown") }
        }
    }
}

extension PebblePage: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async
        -> URL?
    {
        let folder = Self.downloadFolder.appending(path: UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = (suggestedFilename as NSString).lastPathComponent
        let file = folder.appending(path: name.isEmpty ? "file" : name)
        downloads[ObjectIdentifier(download)] = file
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        savedFile = downloads.removeValue(forKey: ObjectIdentifier(download)).map(SavedFile.init)
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        downloads[ObjectIdentifier(download)] = nil
    }

    /// Downloads do not leave pebble either.
    func download(
        _ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> WKDownload.RedirectPolicy {
        address?.contains(request.url) == true ? .allow : .cancel
    }
}
