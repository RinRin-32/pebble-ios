import SwiftUI
import UIKit

struct SettingsView: View {
    let model: AppModel
    let isFirstRun: Bool
    @Bindable private var settings: Settings

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var text = ""
    @State private var result: String?
    @State private var isGood = false
    @State private var isTesting = false
    @State private var asksLogout = false
    @State private var lists: [EntryKind: [EntryList]] = [:]

    init(model: AppModel, isFirstRun: Bool) {
        (self.model, self.isFirstRun, settings) = (model, isFirstRun, model.settings)
    }

    var body: some View {
        NavigationStack {
            Form {
                server
                if !isFirstRun {
                    entries(.event)
                    entries(.reminder)
                    if settings.access.hasEntries { changes }
                    location
                    account
                }
            }
            .disabled(model.isLeaving)
            .interactiveDismissDisabled(model.isLeaving)
            .navigationTitle(isFirstRun ? "Welcome to pebble" : "App settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.isLeaving {
                    ProgressView()
                } else {
                    Button(isFirstRun ? "Open" : "Done", action: finish).disabled(isFirstRun && text.isEmpty)
                }
            }
            .task {
                text = settings.address?.url.absoluteString ?? ""
                await loadLists()
            }
        }
    }

    private var server: some View {
        Section {
            TextField("https://my-server.example.ts.net", text: $text)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(test)
                .onChange(of: text) { result = nil }
                .accessibilityIdentifier("address")
            Button(action: test) {
                HStack {
                    Text("Test connection")
                    Spacer()
                    if isTesting { ProgressView() }
                }
            }
            .disabled(isTesting || text.isEmpty)
            if let result {
                Label(result, systemImage: isGood ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(isGood ? .green : .orange)
                    .accessibilityIdentifier("result")
            }
        } header: {
            Text("Address of your pebble")
        } footer: {
            Text("Usually its Tailscale name. Your login is sent only to this address.")
        }
    }

    private func entries(_ kind: EntryKind) -> some View {
        Section {
            Toggle(kind.name, isOn: isOn(kind))
            if settings.access.isOn(kind) {
                if model.allowed.entries.contains(kind) {
                    ForEach(lists[kind] ?? []) { list in
                        Toggle(list.name, isOn: isPicked(kind, list.id)).padding(.leading)
                    }
                } else {
                    Button("Allow \(kind.name) in iOS Settings") {
                        openURL(URL(string: UIApplication.openSettingsURLString)!)
                    }
                }
            }
        } footer: {
            if settings.access.isOn(kind) {
                Text("pebble sees only what is switched on here, and only while this app is open.")
            }
        }
    }

    private var changes: some View {
        Section {
            Toggle("Let pebble make changes", isOn: $settings.access.changes)
                .onChange(of: settings.access.changes) { model.device.settingsChanged() }
        } footer: {
            Text(
                "Off: pebble can only read. On: pebble asks in the chat before each change. "
                    + "Events with other people never change. In a calendar you share, the others see changes.")
        }
    }

    private var location: some View {
        Section {
            Toggle("Location", isOn: isLocationOn)
            if settings.access.location {
                if model.allowed.location {
                    Toggle("Exact position", isOn: $settings.access.exactLocation).padding(.leading)
                } else {
                    Button("Allow Location in iOS Settings") {
                        openURL(URL(string: UIApplication.openSettingsURLString)!)
                    }
                }
            }
        } footer: {
            Text(
                "For places near you. What pebble learns stays in the chat, for everyone who can read it. "
                    + "pebble can ask only while the app is in front, and you see it each time. "
                    + "Without “Exact position” it learns only the area. "
                    + "Apple is asked for places and for the name of the town.")
        }
    }

    private var account: some View {
        Section {
            LabeledContent("Connection for chats", value: model.device.state.text)
            if case .held = model.device.state {
                Button("Connect again", action: model.device.connectAgain)
            }
            Button("Reload pebble") {
                model.page.reload()
                finish()
            }
            Button("Log out", role: .destructive) { asksLogout = true }
                .confirmationDialog(
                    "Log out of pebble on this device?", isPresented: $asksLogout, titleVisibility: .visible
                ) {
                    Button("Log out", role: .destructive) {
                        Task {
                            guard !model.isLeaving else { return }
                            await model.logOut()
                            dismiss()
                        }
                    }
                }
        } footer: {
            Text("Version \(Bundle.main.version)")
        }
    }

    // MARK: Actions

    private func test() {
        do {
            let address = try ServerAddress(text)
            isTesting = true
            Task {
                let check = await ConnectionCheck.run(address)
                isTesting = false
                show(check.message, good: check == .pebble)
            }
        } catch {
            show(error.message, good: false)
        }
    }

    private func finish() {
        do {
            let address = try ServerAddress(text)
            Task {
                guard !model.isLeaving else { return }
                await model.use(address)
                if !isFirstRun { dismiss() }
            }
        } catch {
            show(error.message, good: false)
        }
    }

    private func show(_ message: String, good: Bool) {
        (result, isGood) = (message, good)
    }

    private func isOn(_ kind: EntryKind) -> Binding<Bool> {
        Binding {
            settings.access.isOn(kind)
        } set: { on in
            if kind == .event { settings.access.calendar = on } else { settings.access.reminders = on }
            Task {
                if on { _ = await model.store.ask(kind) }
                model.permissionsChanged()
                await loadLists()
            }
        }
    }

    private var isLocationOn: Binding<Bool> {
        Binding {
            settings.access.location
        } set: { on in
            settings.access.location = on
            Task {
                if on { await model.locator.ask() }
                model.permissionsChanged()
            }
        }
    }

    private func isPicked(_ kind: EntryKind, _ id: String) -> Binding<Bool> {
        Binding {
            settings.access.picked(kind).contains(id)
        } set: { on in
            let key = kind == .event ? \Access.calendarIDs : \Access.listIDs
            if on { settings.access[keyPath: key].insert(id) } else { settings.access[keyPath: key].remove(id) }
        }
    }

    private func loadLists() async {
        for kind in EntryKind.allCases where settings.access.isOn(kind) && model.allowed.entries.contains(kind) {
            lists[kind] = await model.store.lists(kind)
        }
    }
}

extension DeviceConnection.State {
    var text: String {
        switch self {
        case .off: "Off"
        case .loggedOut: "Log in to pebble first"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .notSupported: "This pebble is too old for it"
        case .waiting: "Not connected, trying again"
        case .held(.replaced): "Used by another connection"
        case .held(.disconnected): "Disconnected in pebble"
        case .held(.tooMany): "Too many devices in pebble"
        }
    }
}
