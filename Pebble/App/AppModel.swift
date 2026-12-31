import Observation
import SwiftUI

@MainActor @Observable
final class AppModel {
    let settings: Settings
    let page = PebblePage()
    let store = EventKitStore()
    let device: DeviceConnection
    var showsSettings = false
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid

    init() {
        let settings = Settings()
        self.settings = settings
        device = DeviceConnection(settings: settings, store: store) { [page] in await page.login(for: $0) }
        page.openSettings = { [weak self] in self?.showsSettings = true }
        page.loginChanged = { [weak self] in self?.device.restart() }
        if let address = settings.address { page.load(address) }
        device.settingsChanged()
    }

    /// Opens pebble at a new address. What the old one stored here is removed.
    func use(_ address: ServerAddress) async {
        guard address != settings.address else { return }
        if settings.address != nil { await page.forget() }
        settings.use(address)
        page.load(address)
        device.connectAgain()
    }

    func logOut() async {
        await page.forget()
        page.reload()
    }

    func phaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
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
