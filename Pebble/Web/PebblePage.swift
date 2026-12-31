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

    private(set) var problem: ConnectionCheck?
    /// False while pebble's own menu, where "App settings" is, cannot be used.
    private(set) var hasMenu = true
    /// "light", "dark", or empty to follow iOS.
    private(set) var theme = ""
    var popup: Popup?
    var savedFile: SavedFile?

    @ObservationIgnored let view: WKWebView
    @ObservationIgnored var openSettings: () -> Void = {}
    /// The login cookie came, went or was renewed.
    @ObservationIgnored var loginChanged: () -> Void = {}
    @ObservationIgnored var openOutside: (URL) -> Void = { UIApplication.shared.open($0) }
    @ObservationIgnored private var address: ServerAddress?
    @ObservationIgnored private var rules: [ObjectIdentifier: NavigationRules] = [:]
    @ObservationIgnored private var lastLogin: String?
    @ObservationIgnored private var isForgetting = false
    @ObservationIgnored private var microphone: NSKeyValueObservation?
    @ObservationIgnored private var downloads: [ObjectIdentifier: URL] = [:]
    private static let downloadFolder = FileManager.default.temporaryDirectory.appending(path: "Downloads")
    private static let log = Logger(subsystem: "io.github.rinrin32.pebble.ios", category: "page")
    private static let world = WKContentWorld.world(name: "pebble-app")

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = "pebble-ios/\(Bundle.main.version)"
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isFraudulentWebsiteWarningEnabled = false
        // Voice mode speaks some time after the tap that started it.
        config.mediaTypesRequiringUserActionForPlayback = []
        view = WKWebView(frame: .zero, configuration: config)
        super.init()
        // What an earlier run saved was shared or dropped by now.
        try? FileManager.default.removeItem(at: Self.downloadFolder)

        let source = try! String(
            contentsOf: Bundle.main.url(forResource: "page", withExtension: "js")!, encoding: .utf8)
        config.userContentController.addUserScript(
            WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world))
        config.userContentController.add(self, contentWorld: Self.world, name: "pebbleApp")
        config.websiteDataStore.httpCookieStore.add(self)

        prepare(view)
        // Pebble places itself around the notch, the keyboard and the home bar.
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.bounces = false
        view.isOpaque = false
        view.backgroundColor = UIColor(named: "Background")
        // The page asks for this itself, but only newer iOS versions allow it in apps.
        microphone = view.observe(\.microphoneCaptureState) { view, _ in
            MainActor.assumeIsolated {
                UIApplication.shared.isIdleTimerDisabled = view.microphoneCaptureState == .active
            }
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification, object: nil)
    }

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
        trust(address)
        view.load(URLRequest(url: address.url))
    }

    /// From now on this address is pebble, and no other.
    func trust(_ address: ServerAddress) {
        self.address = address
        rules = [ObjectIdentifier(view): NavigationRules(address: address)]
        view.configuration.preferences.isFraudulentWebsiteWarningEnabled = false
        problem = nil
        hasMenu = true
    }

    func reload() {
        if let address { load(address) }
    }

    /// Removes the login and everything else pebble's pages stored here.
    func forget() async {
        isForgetting = true
        // The pages end first: they could renew the login while it is removed.
        if let popup { await end(popup.view) }
        popup = nil
        await step("end page") { await end(view) }
        // The login first: the rest may take long.
        await step("remove login 1") { await removeLogin() }
        let store = view.configuration.websiteDataStore
        var types = WKWebsiteDataStore.allWebsiteDataTypes()
        // Only browsers may remove this. Here it fails, and on iOS 27 it can block for minutes.
        if #available(iOS 26, *) { types.remove(WKWebsiteDataTypeScreenTime) }
        await atMost(.seconds(5), "Removing the data") { [types] in
            await step("removeData", waits: false) {
                await store.removeData(ofTypes: types, modifiedSince: .distantPast)
            }
        }
        await step("remove login 2") { await removeLogin() }
        isForgetting = false
        await step("read login") { await readLogin() }
    }

    private func removeLogin() async {
        guard let address else { return }
        let cookies = view.configuration.websiteDataStore.httpCookieStore
        for cookie in await cookies.allCookies() where address.isLogin(cookie) {
            await cookies.deleteCookie(cookie)
        }
    }

    /// WebKit waits for an answer of every page, and a page that hangs gives none. The work
    /// itself goes on after the limit.
    private func atMost(_ limit: DispatchTimeInterval, _ name: String, _ work: @escaping @MainActor () async -> Void)
        async
    {
        let (finished, end) = AsyncStream<Bool>.makeStream()
        Task {
            await work()
            end.yield(true)
        }
        // Not `Task.sleep`: that waits for a free thread, and the system may have blocked them all.
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) { end.yield(false) }
        for await inTime in finished {
            if !inTime { Self.log.error("\(name, privacy: .public) took too long, going on") }
            break
        }
    }

    /// Turns microphone and camera off and replaces the page with an empty one.
    private func end(_ view: WKWebView) async {
        await atMost(.seconds(2), "Ending microphone and camera") {
            await view.setMicrophoneCaptureState(.none)
            await view.setCameraCaptureState(.none)
        }
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
        // At most five seconds, for a page that hangs.
        for _ in 0..<250 where view.isLoading { try? await Task.sleep(for: .milliseconds(20)) }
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
        Task { @MainActor in wake() }
    }

    // MARK: Login

    /// The `Cookie` header for `address`: pebble's login and nothing else.
    func login(for address: ServerAddress) async -> String? {
        let login = await readLogin(for: address)
        // Known from now on, so that a logout is noticed also after a new start.
        if address == self.address { lastLogin = login }
        return login
    }

    private func readLogin(for address: ServerAddress) async -> String? {
        guard !isForgetting else { return nil }
        let cookies = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
        return cookies.first(where: address.isLogin).map { "\($0.name)=\($0.value)" }
    }

    private func readLogin() async {
        guard let address else { return }
        let login = await readLogin(for: address)
        guard login != lastLogin else { return }
        lastLogin = login
        loginChanged()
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
        Task { await readLogin() }
    }
}

extension PebblePage: WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === view, isPebble(message.frameInfo), let body = message.body as? [String: Any]
        else { return }
        if body["settings"] as? Bool == true { openSettings() }
        if let menu = body["menu"] as? Bool { hasMenu = menu }
        if let theme = body["theme"] as? String { self.theme = theme }
    }
}

extension PebblePage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let address else { return .cancel }
        let url = action.request.url
        let frame: NavigationRules.Frame = action.targetFrame.map { $0.isMainFrame ? .main : .inner } ?? .newWindow
        let decision = rules[ObjectIdentifier(webView), default: NavigationRules(address: address)].decide(
            url, in: frame, clicked: action.navigationType == .linkActivated)
        // Until iOS has checked a page for fraud, its dialogs wait, and with them the page. On
        // iOS 27 that can be for ever. So not for pebble itself, only while signing in elsewhere.
        view.configuration.preferences.isFraudulentWebsiteWarningEnabled = rules.values.contains(where: \.isSigningIn)
        switch decision {
        case .allow: return action.shouldPerformDownload ? .download : .allow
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

/// Diagnosis only: the time before and after a step, and a file that names the step being waited for.
@MainActor func step<T>(_ name: String, waits: Bool = true, _ work: () async throws -> T) async rethrows -> T {
    let begin = Date.now
    print("STEP \(begin.formatted(.iso8601.time(includingFractionalSeconds: true))) begin \(name)")
    if waits { try? name.write(toFile: "/tmp/pebble-step", atomically: true, encoding: .utf8) }
    defer {
        print(
            "STEP \(Date.now.formatted(.iso8601.time(includingFractionalSeconds: true))) end   \(name), \(Date.now.timeIntervalSince(begin)) s"
        )
        if waits { try? FileManager.default.removeItem(atPath: "/tmp/pebble-step") }
    }
    return try await work()
}
