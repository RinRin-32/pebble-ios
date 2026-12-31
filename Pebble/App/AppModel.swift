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
    /// What iOS allows. The settings show it, and iOS does not tell them about changes.
    private(set) var allowed: Allowed
    @ObservationIgnored private let look: () -> Allowed
    let device: DeviceConnection
    var showsSettings = false
    /// Logging out, or going to another address. It can take half a minute.
    private(set) var isLeaving = false
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid

    /// Finishes a logout that the app was closed in.
    @ObservationIgnored private(set) var starting: Task<Void, Never>?

    init(
        settings: Settings = Settings(), data: any WebData = WebKitData(), limit: Limit = Limit(),
        look: @escaping () -> Allowed = { .now }
    ) {
        (self.look, allowed) = (look, look())
        self.settings = settings
        page = PebblePage(defaults: settings.defaults, data: data, limit: limit)
        let entries = EntryService(store: store) { await settings.access }
        let shown = Shown()
        let places = PlaceService(
            store: locator, access: { await settings.access }, isInFront: { await UIApplication.shared.isInFront },
            used: { await shown.tell($0) })
        device = DeviceConnection(
            settings: settings,
            around: .init(
                status: {
                    DeviceStatus(settings.access, hasLocation: Locator.hasAccess, hasAccess: EventKitStore.hasAccess)
                },
                login: { [page] in await page.login(for: $0) })
        ) { request in
            request.action.isPlace ? await places.handle(request) : await entries.handle(request)
        }
        shown.show = { [weak self] in self?.show($0) }
        page.openSettings = { [weak self] in self?.showsSettings = true }
        page.loginChanged = { [weak self] in self?.device.restart() }
        settings.accessReduced = { [weak self] in self?.device.accessReduced() }
        if page.hasToFinishLogout {
            // Logging out needs it, also when this start does not get further.
            if let address = settings.address { page.trust(address) }
            starting = Task { if await page.finishLogout() { open() } }
        } else {
            open()
        }
    }

    private func open() {
        if let address = settings.address { page.load(address) }
        device.connectAgain()
    }

    /// Opens pebble at a new address. What the old one stored here is removed.
    func use(_ address: ServerAddress) async {
        guard !isLeaving else { return }
        isLeaving = true
        defer { isLeaving = false }
        await starting?.value
        guard address != settings.address else { return }
        device.disconnect()
        if settings.address != nil, await !page.forget() { return }
        settings.use(address)
        page.load(address)
        device.connectAgain()
    }

    func logOut() async {
        guard !isLeaving else { return }
        isLeaving = true
        defer { isLeaving = false }
        await starting?.value
        device.disconnect()
        guard await page.forget() else { return }
        page.reload()
        device.restart()
    }

    /// Asks pebble in a new chat, for Siri and shortcuts.
    func ask(_ question: String) async throws -> Ask.Outcome {
        guard settings.shortcuts else { throw AskProblem.switchedOff }
        guard let address = settings.address else { throw AskProblem.noAddress }
        // Siri may have started the app just now, with a logout still to finish.
        await starting?.value
        guard let cookie = await page.login(for: address) else { throw AskProblem.loggedOut }
        return try await Ask(api: PebbleAPI(address: address, cookie: cookie)).run(question)
    }

    func openFromShortcut(_ action: PebblePage.Action) throws {
        guard settings.shortcuts else { throw AskProblem.switchedOff }
        showsSettings = false
        page.perform(action)
    }

    private func show(_ notice: String) {
        self.notice = notice
        Task {
            try? await Task.sleep(for: .seconds(5))
            if self.notice == notice { self.notice = nil }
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
            endBackground()
            // Some time to finish a request. iOS says when it is over.
            background = UIApplication.shared.beginBackgroundTask { [weak self] in
                MainActor.assumeIsolated { self?.leave() }
            }
        case .active:
            endBackground()
            allowed = look()
            device.resume()
            page.wake()
        default: break
        }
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

extension UIApplication {
    fileprivate var isInFront: Bool { applicationState == .active }
}
