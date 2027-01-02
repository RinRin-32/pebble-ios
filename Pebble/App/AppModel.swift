import Observation
import PebbleProtocol
import SwiftUI

@MainActor @Observable
final class AppModel {
    /// The one of the app. Made at the first use, never in the `init` of the
    /// app: a web view made before `UIApplication` crashes at the first touch.
    static let main = AppModel()

    let settings: Settings
    let page: PebblePage
    let store = EventKitStore()
    let locator = Locator()
    /// What pebble just did with the location, shown for a moment.
    private(set) var notice: String?
    @ObservationIgnored private var noticeEnd: Task<Void, Never>?
    /// What iOS allows. The settings show it, and iOS does not tell them about changes.
    private(set) var allowed: Allowed
    @ObservationIgnored private let look: () -> Allowed
    let device: DeviceConnection
    /// Answers a request of pebble, for the connection.
    @ObservationIgnored let answer: DeviceConnection.Handler
    var showsSettings = false
    /// An address was typed in the settings and is not saved yet.
    @ObservationIgnored var hasUnsavedAddress = false
    @ObservationIgnored private let phone: Phone
    @ObservationIgnored private let web: URLSession
    @ObservationIgnored private var questions: [Question] = []
    /// Another number after a logout, a new address or switching the shortcuts off:
    /// what began before must not go on.
    @ObservationIgnored private var visit = 0
    @ObservationIgnored private var lock: (any NSObjectProtocol)?
    @ObservationIgnored private var lockWatch: Timer?
    @ObservationIgnored private var loginWatch: Timer?
    /// How often the app looked with nothing going on that a lock would end.
    @ObservationIgnored private var quietLooks = 0
    /// Logging out, or going to another address. It can take half a minute.
    private(set) var isLeaving = false
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid

    /// Finishes a logout that the app was closed in.
    @ObservationIgnored private(set) var starting: Task<Void, Never>?

    init(
        settings: Settings = Settings(), data: any WebData = WebKitData(), limit: Limit = Limit(),
        look: @escaping () -> Allowed = { .now }, phone: Phone = Phone(), web: URLSession = PebbleAPI.session
    ) {
        (self.phone, self.web) = (phone, web)
        (self.look, allowed) = (look, look())
        self.settings = settings
        page = PebblePage(defaults: settings.defaults, data: data, limit: limit)
        let entries = EntryService(store: store) { await settings.access }
        let shown = Shown()
        let gate = Gate()
        let places = PlaceService(
            store: locator, access: { await settings.access }, isInFront: { await phone.state() == .active },
            used: { await shown.tell($0) })
        answer = { request in
            guard await gate.opens(request) else { return .failure(.notInFront) }
            return request.action.isPlace ? await places.handle(request) : await entries.handle(request)
        }
        device = DeviceConnection(
            settings: settings,
            around: .init(
                status: {
                    let allowed = look()
                    return DeviceStatus(
                        settings.access, hasLocation: allowed.location, hasAccess: allowed.entries.contains)
                },
                login: { [page] in await page.login(for: $0) }),
            handle: answer)
        shown.show = { [weak self] in self?.show($0) }
        page.openSettings = { [weak self] in self?.showsSettings = true }
        page.loginChanged = { [weak self] in
            guard let self else { return }
            if !page.hasLogin {
                stopQuestions(.loggedOut)
                SharedLogin.delete()
            }
            device.restart()
            Task { await self.updateSharedLogin() }
        }
        page.loginFound = { [weak self] in
            guard let self else { return }
            device.loginFound()
            Task { await self.updateSharedLogin() }
        }
        gate.asked = { [weak self] in self?.mayUse($0) == true }
        // Siri can start the app without opening it. Then nothing is given out.
        device.suspend()
        settings.shortcutsOff = { [weak self] in self?.stopQuestions(.switchedOff) }
        lock = phone.notices.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: nil
        ) { [weak self] _ in
            guard Thread.isMainThread else { return onMainLoop { self?.locked() } }
            MainActor.assumeIsolated { self?.locked() }
        }
        page.isLocked = { !phone.isUnlocked() }
        page.endedLocked = { [weak self] in self?.locked() }
        page.captureBegan = { [weak self] in self?.watchAgain() }
        settings.accessReduced = { [weak self] in self?.device.accessReduced() }
        if page.hasToFinishLogout {
            // Logging out needs it, also when this start does not get further.
            if let address = settings.address { page.trust(address) }
            SharedLogin.delete()
            starting = Task { if await page.finishLogout(), !isLeaving { open() } }
        } else {
            open()
        }
    }

    private func open() {
        if let address = settings.address { page.load(address) }
        device.connectAgain()
        Task { await updateSharedLogin() }
    }

    /// The share sheet has the login only while it is switched on and there is one.
    func updateSharedLogin() async {
        guard settings.sharing, let address = settings.address else { return SharedLogin.delete() }
        let cookie = await page.login(for: address)
        guard settings.sharing, address == settings.address else { return SharedLogin.delete() }
        // Without an answer it is not known whether there is one: what was there stays.
        guard let cookie else { return page.missedLogin ? () : SharedLogin.delete() }
        SharedLogin(address: address.url.absoluteString, cookie: cookie).save()
    }

    /// Switched off, its login goes at once.
    func sharingChanged() {
        if !settings.sharing { return SharedLogin.delete() }
        Task { await updateSharedLogin() }
    }

    /// Logs out, or opens pebble at a new address. What the old one stored here is removed. Nil if
    /// that already happens, or for the same address. Everything that can be closed is closed before
    /// the first task: that one may have to wait.
    @discardableResult func startLeaving(for new: ServerAddress? = nil) -> Task<Void, Never>? {
        guard !isLeaving, new == nil || new != settings.address else { return nil }
        isLeaving = true
        stopQuestions(.loggedOut)
        device.disconnect()
        SharedLogin.delete()
        if settings.address != nil { page.startForgetting() }
        return Task {
            await finishLeaving(for: new)
            isLeaving = false
        }
    }

    func use(_ address: ServerAddress) async { await startLeaving(for: address)?.value }
    func logOut() async { await startLeaving()?.value }

    private func finishLeaving(for new: ServerAddress?) async {
        await starting?.value
        if settings.address != nil, await !page.forget() { return }
        if let new {
            settings.use(new)
            page.load(new)
            device.connectAgain()
        } else {
            page.reload()
            device.restart()
        }
    }

    /// Asks pebble in a new chat, for Siri and shortcuts. `open` needs the number.
    func ask(_ question: String) async throws -> (Ask.Outcome, visit: Int) {
        guard settings.shortcuts else { throw AskProblem.switchedOff }
        guard let address = settings.address else { throw AskProblem.noAddress }
        guard !isLeaving else { throw AskProblem.loggedOut }
        let (mine, visit) = (Question(), visit)
        questions.append(mine)
        defer {
            questions.removeAll { $0 === mine }
            if questions.isEmpty, !isOpen { device.suspend() }
        }
        // Siri may have started the app just now, with a logout still to finish.
        await starting?.value
        let cookie = await page.login(for: address)
        guard phone.isUnlocked() else { throw AskProblem.locked }
        try mine.check()
        guard let cookie else { throw AskProblem.loggedOut }
        if !isOpen {
            // Only to learn whether pebble needs something of the phone: `mayUse` refuses it.
            device.resume()
            await device.settled(within: .seconds(2))
            try mine.check()
        }
        let ask = Ask(api: PebbleAPI(address: address, cookie: cookie, session: web), refused: mine.refused)
        let work = Task { try await ask.run(question) }
        mine.work = work
        let result = await withTaskCancellationHandler {
            await work.result
        } onCancel: {
            work.cancel()
        }
        try mine.check()
        return (try result.get(), visit)
    }

    private func stopQuestions(_ problem: AskProblem) {
        visit += 1
        questions.forEach { $0.stop(problem) }
    }

    /// The microphone first. No task and nothing sent to the main queue: both can stand still.
    private func locked() {
        var (time, isDone) = (UIBackgroundTaskIdentifier.invalid, false)
        let end = {
            isDone = true
            UIApplication.shared.endBackgroundTask(time)
            time = .invalid
        }
        page.endVoice(end)
        stopLooking()
        stopQuestions(.locked)
        // Without the microphone iOS would stop the app before the page is done.
        time = phone.timeBehind { MainActor.assumeIsolated(end) }
        if isDone { end() }
    }

    /// iOS does not always tell of the lock, so the app also looks while it is behind.
    private func watchLock() {
        stopLooking()
        quietLooks = 0
        let timer = Timer(timeInterval: phone.lookAgain, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.lookForLock() }
        }
        lockWatch = timer
        RunLoop.main.add(timer, forMode: .common)
        lookForLock()
    }

    /// Something is recorded that began behind, perhaps after the app stopped looking.
    private func watchAgain() {
        if phone.state() == .background, lockWatch?.isValid != true { watchLock() }
    }

    private func stopLooking() {
        lockWatch?.invalidate()
        lockWatch = nil
    }

    /// Until the lock, or until the page had no sound and nothing was recorded or asked for a while.
    private func lookForLock() {
        guard phone.isUnlocked() else { return locked() }
        quietLooks = questions.isEmpty && !page.isRecording ? quietLooks + 1 : 0
        if quietLooks > 30 { lockWatch?.invalidate() }
        page.ifSound { [weak self] in
            guard let self, let lockWatch else { return }
            quietLooks = 0
            // It came just as the app stopped looking.
            if !lockWatch.isValid { watchLock() }
        }
    }

    private var isOpen: Bool { phone.state() != .background }

    /// The calendar, reminders and location are only for the app in front.
    private func mayUse(_ request: DeviceRequest) -> Bool {
        if request.action.isPlace ? phone.state() == .active : isOpen { return true }
        let what = request.action.isPlace ? "your location" : request.action.entryKind?.yours ?? "this phone"
        questions.forEach { $0.refuse.yield(Ask.Need(chatID: request.session.id, what: what)) }
        return false
    }

    func openFromShortcut(_ action: PebblePage.Action) throws {
        guard settings.shortcuts else { throw AskProblem.switchedOff }
        guard !hasUnsavedAddress else { throw AskProblem.notSaved }
        showsSettings = false
        page.perform(action)
    }

    /// Goes on with a question in the app, if the person is still logged in as then.
    func open(_ chat: Chat, from visit: Int) {
        guard visit == self.visit, !isLeaving else { return }
        if !hasUnsavedAddress { showsSettings = false }
        page.perform(.open(chat))
    }

    func show(_ notice: String) {
        self.notice = notice
        noticeEnd?.cancel()
        noticeEnd = Task {
            await phone.noticeTime()
            // A newer one, also with the same text, stays its whole time.
            if !Task.isCancelled { self.notice = nil }
        }
    }

    /// After a question of iOS, and after a visit to its settings.
    func permissionsChanged() {
        allowed = look()
        device.settingsChanged()
    }

    func phaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            loginWatch?.invalidate()
            endBackground()
            watchLock()
            guard device.isBusy else { return device.suspend() }
            // Some time to finish a request. iOS says when it is over.
            background = UIApplication.shared.beginBackgroundTask { [weak self] in
                MainActor.assumeIsolated { self?.leave() }
            }
        case .active:
            endBackground()
            stopLooking()
            allowed = look()
            device.resume()
            page.wake()
            watchLogin()
        default: break
        }
    }

    /// Pebble logs in and out without loading a page, and WebKit does not always tell.
    private func watchLogin() {
        loginWatch?.invalidate()
        let timer = Timer(timeInterval: phone.lookForLogin, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.page.lookForLogin() }
        }
        loginWatch = timer
        RunLoop.main.add(timer, forMode: .common)
        page.lookForLogin(anew: true)
    }

    private func leave() {
        device.suspend()
        endBackground()
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }
}

struct Allowed: Equatable {
    var entries: Set<EntryKind>
    var location: Bool

    @MainActor static var now: Allowed {
        Allowed(entries: Set(EntryKind.allCases.filter(EventKitStore.hasAccess)), location: Locator.hasAccess)
    }
}

/// Lets a service made before the model reach it.
@MainActor private final class Shown {
    var show: ((String) -> Void)?
    nonisolated init() {}
    func tell(_ notice: String) { show?(notice) }
}

/// One question that is being asked.
@MainActor private final class Question {
    let refused: AsyncStream<Ask.Need>
    let refuse: AsyncStream<Ask.Need>.Continuation
    var work: Task<Ask.Outcome, any Error>?
    private var problem: AskProblem?

    init() { (refused, refuse) = AsyncStream.makeStream() }

    func stop(_ problem: AskProblem) {
        self.problem = self.problem ?? problem
        work?.cancel()
    }
    func check() throws { if let problem { throw problem } }
}

/// Asks the model for each request of pebble whether the app is in front.
@MainActor private final class Gate {
    var asked: ((DeviceRequest) -> Bool)?
    nonisolated init() {}
    func opens(_ request: DeviceRequest) -> Bool { asked?(request) == true }
}

/// What the model has to know about the phone. Tests put their own here.
@MainActor struct Phone {
    var state: @MainActor () -> UIApplication.State = { UIApplication.shared.applicationState }
    var isUnlocked: @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable }
    /// Asks iOS to let the app finish something after it left the screen. Runs the action if that takes too long.
    var timeBehind: @MainActor (@escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier = {
        UIApplication.shared.beginBackgroundTask(expirationHandler: $0)
    }
    /// How long a notice stays.
    var noticeTime: @MainActor () async -> Void = { try? await pause(for: .seconds(5)) }
    /// Seconds until the app looks again whether the phone is locked.
    var lookAgain: TimeInterval = 1
    /// Seconds until the app in front looks again whether the login has changed.
    var lookForLogin: TimeInterval = 5
    /// Where iOS tells of the lock.
    var notices = NotificationCenter.default
}

extension DeviceError {
    static let notInFront = DeviceError(
        .off, "The pebble app gives this only while it is open in front. Ask the person to open it.")
}
