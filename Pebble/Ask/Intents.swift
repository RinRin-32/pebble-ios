import AppIntents

/// A question to pebble, answered by Siri. It sends something, so the phone has to be unlocked.
struct AskPebble: ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Ask pebble"
    static let description = IntentDescription("Starts a new chat with your question and gives you the answer.")
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication

    @Parameter(title: "Question", requestValueDialog: "What do you want to ask?")
    var question: String

    @Dependency private var model: AppModel

    static var parameterSummary: some ParameterSummary { Summary("Ask pebble \(\.$question)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        switch try await model.ask(question) {
        case .answered(let answer, _):
            return .result(value: answer, dialog: "\(answer.spoken)")
        case .later(let chat):
            throw needsToContinueInForegroundError("This goes on in pebble.") { [model] in
                model.page.perform(.open(chat))
            }
        }
    }
}

struct NewChat: AppIntent {
    static let title: LocalizedStringResource = "New chat"
    static let description = IntentDescription("Opens pebble with a new chat.")
    static let openAppWhenRun = true
    @Dependency private var model: AppModel

    @MainActor func perform() async throws -> some IntentResult {
        try model.openFromShortcut(.newChat)
        return .result()
    }
}

struct StartVoiceMode: AppIntent {
    static let title: LocalizedStringResource = "Start voice mode"
    static let description = IntentDescription("Opens pebble and starts talking in a new chat.")
    static let openAppWhenRun = true
    @Dependency private var model: AppModel

    @MainActor func perform() async throws -> some IntentResult {
        try model.openFromShortcut(.voice)
        return .result()
    }
}

/// Makes them appear in Siri, Spotlight, Shortcuts and for the Action button.
struct PebbleShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskPebble(), phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) something"],
            shortTitle: "Ask pebble", systemImageName: "questionmark.bubble")
        AppShortcut(
            intent: NewChat(), phrases: ["New chat in \(.applicationName)", "New \(.applicationName) chat"],
            shortTitle: "New chat", systemImageName: "square.and.pencil")
        AppShortcut(
            intent: StartVoiceMode(),
            phrases: ["Start voice mode in \(.applicationName)", "Talk to \(.applicationName)"],
            shortTitle: "Voice mode", systemImageName: "waveform")
    }
}
