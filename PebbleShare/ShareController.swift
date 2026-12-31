import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The share sheet's page. It is a program of its own: it gets the login from
/// `SharedLogin`, sends one new chat, and ends.
final class ShareController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let share = Share()
        let view = ShareView(share: share) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let host = UIHostingController(rootView: view)
        addChild(host)
        host.view.frame = self.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.view.addSubview(host.view)
        host.didMove(toParent: self)
        let items = (extensionContext?.inputItems ?? []).compactMap { $0 as? NSExtensionItem }
        Task { await share.load(items) }
    }
}

@MainActor @Observable
final class Share {
    private static let noLogin = "Open pebble, log in, and switch on “Share sheet” in App settings."
    enum State: Equatable { case loading, ready, sending, sent, failed(String) }

    private(set) var state = State.loading
    private(set) var content = SharedContent()
    var note = ""
    /// Why it cannot be sent like this. A shorter note can help, so the page stays.
    var problem: String? {
        do { _ = try content.prepared(note: note) } catch { return error.message }
        return nil
    }

    func load(_ items: [NSExtensionItem]) async {
        guard SharedLogin.read() != nil else {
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
            if kind == .plainText, provider.suggestedName == nil,
                let text = try await provider.loadItem(forTypeIdentifier: id) as? String
            {
                content.add(text: text)
                return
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

    func send() async {
        guard let login = SharedLogin.read(), let address = try? ServerAddress(login.address) else {
            // Logged out or switched off while this page was open.
            state = .failed(Self.noLogin)
            return
        }
        state = .sending
        do {
            let (message, files) = try content.prepared(note: note)
            _ = try await PebbleAPI(address: address, cookie: login.cookie).start(message, files: files)
            state = .sent
        } catch {
            let problem = error as? AskProblem ?? .refused
            state = .failed(String(localized: problem.localizedStringResource))
        }
    }
}

struct ShareView: View {
    @Bindable var share: Share
    let close: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                switch share.state {
                case .loading: ProgressView().frame(maxWidth: .infinity)
                case .failed(let message): Label(message, systemImage: "exclamationmark.triangle")
                case .sent: Label("Sent. The answer is in pebble.", systemImage: "checkmark.circle")
                case .ready, .sending: content
                }
            }
            .navigationTitle("New chat in pebble")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if share.state == .sent {
                    ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) }
                } else {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Send") { Task { await share.send() } }
                            .disabled(share.state != .ready || share.problem != nil)
                    }
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        Section {
            TextField("What should pebble do with it?", text: $share.note, axis: .vertical).lineLimit(3...8)
        } footer: {
            if let problem = share.problem { Text(problem) }
        }
        Section("Shared") {
            ForEach(share.content.texts, id: \.self) { Text($0).lineLimit(4) }
            ForEach(share.content.files.indices, id: \.self) { Label(share.content.files[$0].name, systemImage: "doc") }
        }
        if share.state == .sending { ProgressView().frame(maxWidth: .infinity) }
    }
}
