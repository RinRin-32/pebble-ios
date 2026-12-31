import Observation
import PebbleProtocol
import SwiftUI

@MainActor @Observable
final class AppModel {
    let settings: Settings
    let page = PebblePage()
    let store = EventKitStore()
    let device: DeviceConnection
    var showsSettings = false
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid

    init(settings: Settings = Settings()) {
        self.settings = settings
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
        if let address = settings.address { page.load(address) }
        device.settingsChanged()
    }

    /// Opens pebble at a new address. What the old one stored here is removed.
    func use(_ address: ServerAddress) async {
        guard address != settings.address else { return }
        device.disconnect()
        if settings.address != nil { await page.forget() }
        settings.use(address)
        page.load(address)
        device.connectAgain()
    }

    func logOut() async {
        device.disconnect()
        await page.forget()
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
