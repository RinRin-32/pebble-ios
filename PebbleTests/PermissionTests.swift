import Foundation
import Observation
import SwiftUI
import Testing

@testable import Pebble

@MainActor @Suite struct PermissionTests {
    /// iOS may answer when nothing else redraws the settings any more.
    @Test func theSettingsHearOfAnAnswer() {
        let (defaults, name) = testDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var ios = Allowed(entries: [], location: false)
        let model = AppModel(settings: Settings(defaults: defaults), look: { ios })
        for (change, answer) in [
            ({ model.permissionsChanged() }, Allowed(entries: [.reminder], location: false)),
            ({ model.phaseChanged(.active) }, Allowed(entries: [.event, .reminder], location: true)),
        ] {
            let redraws = Counter()
            withObservationTracking {
                _ = model.allowed
            } onChange: {
                redraws.count += 1
            }
            ios = answer
            change()
            #expect(redraws.count == 1 && model.allowed == answer)
        }
    }
}

private final class Counter: @unchecked Sendable { var count = 0 }
