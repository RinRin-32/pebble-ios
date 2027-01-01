import Foundation
import Observation

/// Everything the person sets, kept in `UserDefaults`. The login is not here:
/// it stays in the web view's cookie store.
@MainActor @Observable
final class Settings {
    private(set) var address: ServerAddress?
    var access: Access {
        didSet {
            if access != oldValue { save() }
            if access.isReduced(from: oldValue) { accessReduced() }
        }
    }
    /// Siri, Shortcuts, Spotlight and the Action button.
    var shortcuts: Bool {
        didSet {
            defaults.set(shortcuts, forKey: "shortcuts")
            if !shortcuts { shortcutsOff() }
        }
    }
    @ObservationIgnored var shortcutsOff: () -> Void = {}
    /// Lets the share sheet have the login.
    var sharing: Bool { didSet { defaults.set(sharing, forKey: "sharing") } }
    @ObservationIgnored var accessReduced: () -> Void = {}
    /// Made on first run. It names this phone to pebble and says nothing else.
    let deviceID: String
    @ObservationIgnored let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        address = defaults.string(forKey: "address").flatMap { try? ServerAddress($0) }
        access = Access(
            calendar: defaults.bool(forKey: "calendar"),
            reminders: defaults.bool(forKey: "reminders"),
            changes: defaults.bool(forKey: "changes"),
            calendarIDs: Set(defaults.stringArray(forKey: "calendarIDs") ?? []),
            listIDs: Set(defaults.stringArray(forKey: "listIDs") ?? []),
            location: defaults.bool(forKey: "location"),
            exactLocation: defaults.bool(forKey: "exactLocation"))
        shortcuts = defaults.bool(forKey: "shortcuts")
        sharing = defaults.bool(forKey: "sharing")
        if let id = defaults.string(forKey: "deviceID") {
            deviceID = id
        } else {
            deviceID = UUID().uuidString.lowercased()
            defaults.set(deviceID, forKey: "deviceID")
        }
    }

    /// The switches were set for one server, so another one starts with all off.
    func use(_ new: ServerAddress) {
        guard new != address else { return }
        if address != nil {
            access = Access()
            shortcuts = false
            sharing = false
        }
        address = new
        defaults.set(new.url.absoluteString, forKey: "address")
    }

    private func save() {
        defaults.set(access.calendar, forKey: "calendar")
        defaults.set(access.reminders, forKey: "reminders")
        defaults.set(access.changes, forKey: "changes")
        defaults.set(access.calendarIDs.sorted(), forKey: "calendarIDs")
        defaults.set(access.listIDs.sorted(), forKey: "listIDs")
        defaults.set(access.location, forKey: "location")
        defaults.set(access.exactLocation, forKey: "exactLocation")
    }
}
