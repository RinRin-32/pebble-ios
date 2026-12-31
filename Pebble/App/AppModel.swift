import Observation
import PebbleProtocol
import SwiftUI

@MainActor @Observable
final class AppModel {
    let settings: Settings
    let page: PebblePage
    let store = EventKitStore()
    let device: DeviceConnection
    var showsSettings = false
    /// Logging out, or going to another address. It can take half a minute.
    private(set) var isLeaving = false
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid

    /// Finishes a logout that the app was closed in.
    @ObservationIgnored private(set) var starting: Task<Void, Never>?

    init(settings: Settings = Settings(), data: any WebData = WebKitData(), limit: Limit = Limit()) {
        self.settings = settings
        page = PebblePage(defaults: settings.defaults, data: data, limit: limit)
        let entries = EntryService(store: store) { await settings.access }
        device = DeviceConnection(
            settings: settings,
            around: .init(
                status: { DeviceStatus(settings.access, hasAccess: EventKitStore.hasAccess) },
                login: { [page] in await page.login(for: $0) }),
            handle: entries.handle)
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
