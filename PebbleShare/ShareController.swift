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
                    ToolbarItem(placement: .cancellationAction) {
                        switch share.state {
                        case .sending: Button("Cancel", action: share.cancel)
                        case .failed: Button("Close", action: close)
                        default: Button("Cancel", action: close)
                        }
                    }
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
            LabeledContent("Address", value: share.address?.url.absoluteString ?? "")
            TextField("What should pebble do with it?", text: $share.note, axis: .vertical).lineLimit(3...8)
        } footer: {
            if let problem = share.problem ?? share.failure { Text(problem) }
        }
        Section("Shared") {
            ForEach(share.content.pages + share.content.texts, id: \.self) { Text($0).lineLimit(4) }
            ForEach(share.content.files.indices, id: \.self) { Label(share.content.files[$0].name, systemImage: "doc") }
        }
        if share.state == .sending { ProgressView().frame(maxWidth: .infinity) }
    }
}
