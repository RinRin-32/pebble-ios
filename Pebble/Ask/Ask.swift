import Foundation

/// One question from Siri or a shortcut: a new chat, and its answer if it comes in time.
struct Ask: Sendable {
    enum Outcome: Equatable, Sendable {
        case answered(String, Chat)
        /// It takes longer, needs an approval or went wrong: the chat shows it.
        case later(Chat)
    }

    let api: PebbleAPI
    /// iOS stops an intent after about 30 seconds.
    var patience = Duration.seconds(20)

    func run(_ question: String) async throws -> Outcome {
        let chat: Chat
        do {
            chat = try await api.start(question)
        } catch let error as URLError {
            throw AskProblem.unreachable(ConnectionCheck(error, address: api.address, tailscaleOn: Tailscale.isOn))
        }
        // From here on the question is sent, so no error may suggest to ask again.
        let answer = await withTaskGroup(of: String?.self) { group in
            group.addTask { try? await wait(for: chat) }
            group.addTask {
                try? await Task.sleep(for: patience)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
        return answer.map { .answered($0, chat) } ?? .later(chat)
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
