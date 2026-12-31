/// What pebble may do with the entries on this phone, as switched on in Settings.
struct Access: Equatable, Sendable {
    var calendar = false
    var reminders = false
    /// Creating, changing and deleting. Off means pebble can only read.
    var changes = false
    var calendarIDs: Set<String> = []
    var listIDs: Set<String> = []

    func isOn(_ kind: EntryKind) -> Bool { kind == .event ? calendar : reminders }
    func picked(_ kind: EntryKind) -> Set<String> { kind == .event ? calendarIDs : listIDs }
    func isReduced(from old: Access) -> Bool {
        old.calendar && !calendar || old.reminders && !reminders || old.changes && !changes
            || !calendarIDs.isSuperset(of: old.calendarIDs) || !listIDs.isSuperset(of: old.listIDs)
    }
    var isAnythingOn: Bool { calendar || reminders }
}

enum EntryKind: Sendable, CaseIterable { case event, reminder }
