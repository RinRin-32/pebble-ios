import Foundation
import Observation
import UniformTypeIdentifiers

/// What the share sheet's page shows and does.
@MainActor @Observable
final class Share {
    private static let noLogin = "Open pebble, log in, and switch on “Share sheet” in App settings."
    enum State: Equatable { case loading, ready, sending, sent, failed(String) }

    private(set) var state = State.loading
    private(set) var content = SharedContent()
    /// Where it goes. It stays the same while the page is open.
    private(set) var address: ServerAddress?
    /// Why the last try failed. The text is still there for another one.
    private(set) var failure: String?
    var note = ""
    private var sending: Task<Void, any Error>?
    private let read: () -> SharedLogin?
    private let session: URLSession

    init(read: @escaping () -> SharedLogin? = SharedLogin.read, session: URLSession = PebbleAPI.session) {
        (self.read, self.session) = (read, session)
    }

    /// Why it cannot be sent like this. A shorter note can help, so the page stays.
    var problem: String? {
        do { _ = try content.prepared(note: note) } catch { return error.message }
        return nil
    }

    func load(_ items: [NSExtensionItem]) async {
        address = read().flatMap { try? ServerAddress($0.address) }
        guard address != nil else {
            state = .failed(Self.noLogin)
            return
        }
        do {
            for item in items {
                for provider in item.attachments ?? [] { try await add(provider) }
            }
            _ = try content.prepared(note: "")
            state = .ready
        } catch let problem as SharedContent.Problem {
            state = .failed(problem.message)
        } catch {
            state = .failed("This could not be read.")
        }
    }

    private func add(_ provider: NSItemProvider) async throws {
        // A picture or file also offers its address: the file itself comes first.
        for kind in [UTType.image, .pdf, .url, .plainText, .text, .data] {
            guard let id = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: kind) == true })
            else { continue }
            if kind == .url, id != UTType.fileURL.identifier {
                if let url = try await provider.loadItem(forTypeIdentifier: id) as? URL {
                    content.add(text: url.absoluteString)
                }
                return
            }
            if id == UTType.fileURL.identifier { continue }
            if kind == .plainText, provider.suggestedName == nil {
                // Apps give it as text or as its bytes.
                let item = try await provider.loadItem(forTypeIdentifier: id)
                if let text = item as? String ?? (item as? Data).flatMap({ String(data: $0, encoding: .utf8) }) {
                    content.add(text: text)
                    return
                }
            }
            let (data, name) = try await Self.file(provider, id)
            try content.add(file: data, name: provider.suggestedName ?? name, type: UTType(id) ?? .data)
            return
        }
        throw SharedContent.Problem.nothing
    }

    private static func file(_ provider: NSItemProvider, _ id: String) async throws -> (Data, String) {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: id) { url, error in
                continuation.resume(
                    with: Result {
                        guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                        // An extension has little memory: look before reading.
                        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                        guard size <= 50 * 1024 * 1024 else {
                            throw SharedContent.Problem.tooBig(url.lastPathComponent, "4 MB")
                        }
                        return (try Data(contentsOf: url, options: .mappedIfSafe), url.lastPathComponent)
                    })
            }
        }
    }

    /// Sends it, unless `cancel` comes first.
    func send() async {
        guard state == .ready else { return }
        // Logged out, switched off or another address while this page was open.
        guard let login = read(), let address = try? ServerAddress(login.address) else {
            state = .failed(Self.noLogin)
            return
        }
        guard address == self.address else {
            state = .failed("pebble has another address now. Share it again.")
            return
        }
        (state, failure) = (.sending, nil)
        let work = Task { [content, note, session] in
            let (message, files) = try content.prepared(note: note)
            _ = try await PebbleAPI(address: address, cookie: login.cookie, session: session)
                .start(message, files: files)
        }
        sending = work
        do {
            try await work.value
            state = .sent
        } catch {
            let problem = error as? AskProblem ?? .refused
            let message = String(localized: problem.localizedStringResource)
            // A second try is only for what surely did not arrive.
            if problem == .maybeAsked { state = .failed(message) } else { (state, failure) = (.ready, message) }
        }
    }

    /// Stops what is being sent. pebble may have it already, and the page says so.
    func cancel() { sending?.cancel() }
}
