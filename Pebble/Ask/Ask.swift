import Foundation

/// One question from Siri or a shortcut: a new chat, and its answer if it comes in time.
struct Ask: Sendable {
    enum Outcome: Equatable, Sendable {
        case answered(String, Chat)
        /// It takes longer, needs an approval or went wrong: the chat shows it.
        case later(Chat)
        /// It asked for something that is only for the open app.
        case needsApp(Need, Chat)
    }
    /// What a chat asked this phone for, and did not get.
    struct Need: Equatable, Sendable {
        var chatID: String
        var what: String
    }

    let api: PebbleAPI
    /// iOS stops an intent after about 30 seconds.
    var patience = Duration.seconds(20)
    /// What pebble was refused meanwhile, for any chat.
    var refused = AsyncStream<Need> { $0.finish() }

    func run(_ question: String) async throws -> Outcome {
        guard question.unicodeScalars.count <= PebbleAPI.maxQuestion else { throw AskProblem.tooLong }
        let chat = try await api.start(question)
        // From here on the question is sent, so no error may suggest to ask again.
        return await withTaskGroup(of: Outcome?.self) { group in
            group.addTask { (try? await wait(for: chat)).flatMap { $0 }.map { .answered($0, chat) } ?? .later(chat) }
            group.addTask {
                try? await Task.sleep(for: patience)
                return .later(chat)
            }
            group.addTask {
                for await need in refused where need.chatID == chat.id { return .needsApp(need, chat) }
                return nil  // nothing was refused
            }
            defer { group.cancelAll() }
            for await outcome in group { if let outcome { return outcome } }
            return .later(chat)
        }
    }

    private func wait(for chat: Chat) async throws -> String? {
        for try await state in try await api.states(of: chat) {
            switch state {
            case "attention", "error": return nil
            // Also said before it begins: then there is no answer yet.
            case "idle": if let answer = try await api.answer(in: chat) { return answer }
            default: break
            }
        }
        return nil
    }
}

extension String {
    /// Without Markdown, and short enough to listen to.
    var spoken: String {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        let plain = (try? AttributedString(markdown: self, options: options)).map { String($0.characters) } ?? self
        let text = plain.split(separator: "\n").map { line in
            String(line.trimmingPrefix(/\s*(#+|[-*•]|>)\s+/))
        }.joined(separator: "\n")
        guard text.count > 600 else { return text }
        let start = text.prefix(600)
        let end = start.lastIndex { ".!?。\n".contains($0) } ?? start.lastIndex(of: " ") ?? start.endIndex
        return start[..<end] + "… The rest is in pebble."
    }
}
