import PebbleProtocol

extension DeviceStatus {
    /// What this phone can do for pebble right now. `changes` lets pebble leave
    /// out the tools that would be refused anyway.
    init(_ access: Access, hasLocation: Bool, hasAccess: (EntryKind) -> Bool) {
        var capabilities: [String] = []
        if access.calendar && hasAccess(.event) { capabilities.append("calendar") }
        if access.reminders && hasAccess(.reminder) { capabilities.append("reminders") }
        if access.location && hasLocation { capabilities.append("location") }
        self.init(
            enabled: !capabilities.isEmpty, capabilities: capabilities,
            permissions: [
                "calendar": hasAccess(.event), "reminders": hasAccess(.reminder), "changes": access.changes,
                "location": hasLocation,
            ])
    }
}

extension DeviceError {
    static func off(_ name: String) -> DeviceError {
        DeviceError(.off, "\(name) access is switched off in the pebble app.")
    }
    static func noPermission(_ name: String) -> DeviceError {
        DeviceError(.permission, "iOS does not let the pebble app use \(name).")
    }
}

/// Why the connection is closed until the person does something.
enum Hold: Equatable {
    case replaced, disconnected, tooMany

    /// For the close codes of docs/PROTOCOL.md. After any other the app connects again.
    init?(closeCode: Int) {
        switch closeCode {
        case 4000: self = .replaced
        case 4003: self = .disconnected
        case 4008: self = .tooMany
        default: return nil
        }
    }
}

/// What the log says about a request: action and outcome, never titles, notes
/// or messages (docs/SAFETY.md, rule 5).
func logLine(_ action: Action, _ result: Result<JSONValue, DeviceError>) -> String {
    let outcome = if case .failure(let error) = result { error.code.rawValue } else { "ok" }
    return "\(action.rawValue): \(outcome)"
}
