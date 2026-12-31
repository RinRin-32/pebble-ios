/// What pebble may do with the entries on this phone, as switched on in Settings.
struct Access: Equatable, Sendable {
    var calendar = false
    var reminders = false
    /// Creating, changing and deleting. Off means pebble can only read.
    var changes = false
    var calendarIDs: Set<String> = []
    var listIDs: Set<String> = []
    var location = false
    /// Off: pebble learns the area, not the spot.
    var exactLocation = false

    func isOn(_ kind: EntryKind) -> Bool { kind == .event ? calendar : reminders }
    func picked(_ kind: EntryKind) -> Set<String> { kind == .event ? calendarIDs : listIDs }
    func isReduced(from old: Access) -> Bool {
        old.calendar && !calendar || old.reminders && !reminders || old.changes && !changes
            || old.location && !location || old.exactLocation && !exactLocation
            || !calendarIDs.isSuperset(of: old.calendarIDs) || !listIDs.isSuperset(of: old.listIDs)
    }
    var hasEntries: Bool { calendar || reminders }
}

enum EntryKind: Sendable, CaseIterable {
    case event, reminder

    /// For a sentence to the person.
    var yours: String { self == .event ? "your calendar" : "your reminders" }
}
