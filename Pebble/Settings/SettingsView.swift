import SwiftUI
import UIKit

/// The parts of the settings, with the names and the order of the Mac app.
enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "General"
    case entries = "Calendar and reminders"
    case location = "Location"
    case siri = "Siri and Shortcuts"
    case sharing = "Share sheet"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .entries: "calendar"
        case .location: "location"
        case .siri: "mic"
        case .sharing: "square.and.arrow.up"
        }
    }
}

struct SettingsView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var path: [SettingsSection] = []
    /// Kept here, so that an address that is not saved yet survives going back to the list.
    @State private var address: String
    @State private var problem: String?
    @State private var asksToSave = false

    init(model: AppModel) {
        self.model = model
        _address = State(initialValue: model.settings.address?.url.absoluteString ?? "")
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                ForEach(SettingsSection.allCases) { section in
                    NavigationLink(value: section) {
                        LabeledContent {
                            if needsAttention(section) {
                                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.warning)
                                    .accessibilityLabel("Needs attention")
                            } else {
                                Text(state(section))
                            }
                        } label: {
                            Label(section.rawValue, systemImage: section.symbol)
                        }
                    }
                    .listRowBackground(Color.card)
                }
            }
            .settingsLook("Settings", isBusy: model.isLeaving)
            .toolbar {
                if !model.isLeaving {
                    Button("Done") { if isChanged { asksToSave = true } else { dismiss() } }
                        .confirmationDialog(
                            "Save the new address?", isPresented: $asksToSave, titleVisibility: .visible
                        ) {
                            Button("Save", action: save)
                            Button("Don’t save", role: .destructive) { dismiss() }
                        } message: {
                            Text(address)
                        }
                }
            }
            .navigationDestination(for: SettingsSection.self) { section in
                switch section {
                case .general:
                    GeneralSettings(
                        model: model, address: $address, problem: $problem, save: isChanged ? { save() } : nil,
                        leave: leave)
                case .entries: EntrySettings(model: model)
                case .location: LocationSettings(model: model)
                case .siri: SiriSettings(settings: model.settings)
                case .sharing: SharingSettings(model: model)
                }
            }
        }
        .tint(.moss)
        .interactiveDismissDisabled(isChanged)
        .onChange(of: isChanged, initial: true) { model.hasUnsavedAddress = isChanged }
        .onDisappear { model.hasUnsavedAddress = false }
    }

    private var isChanged: Bool { !address.isEmpty && (try? ServerAddress(address)) != model.settings.address }

    private func save() {
        do {
            let new = try ServerAddress(address)
            leave { model.startLeaving(for: new) }
        } catch {
            problem = error.message
            path = [.general]
        }
    }

    /// Begins at once, and closes the settings when it is done.
    private func leave(_ begin: () -> Task<Void, Never>?) {
        guard !model.isLeaving else { return }
        let work = begin()
        Task {
            await work?.value
            dismiss()
        }
    }

    private func state(_ section: SettingsSection) -> String {
        let access = model.settings.access
        return switch section {
        case .general: isChanged ? "Not saved" : ""
        case .entries: access.calendar || access.reminders ? "On" : "Off"
        case .location: access.location ? "On" : "Off"
        case .siri: model.settings.shortcuts ? "On" : "Off"
        case .sharing: model.settings.sharing ? "On" : "Off"
        }
    }

    private func needsAttention(_ section: SettingsSection) -> Bool {
        let access = model.settings.access
        return switch section {
        case .general: if case .held = model.device.state { true } else { false }
        case .entries: EntryKind.allCases.contains { access.isOn($0) && !model.allowed.entries.contains($0) }
        case .location: access.location && !model.allowed.location
        case .siri, .sharing: false
        }
    }
}

/// The first start: only the address.
struct WelcomeView: View {
    let model: AppModel
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form { AddressSection(text: $text, problem: $problem) }
                .settingsLook("Welcome to pebble", isBusy: model.isLeaving)
                .toolbar {
                    if !model.isLeaving { Button("Open", action: open).disabled(text.isEmpty) }
                }
        }
        .tint(.moss)
    }

    private func open() {
        do {
            let address = try ServerAddress(text)
            model.startLeaving(for: address)
        } catch {
            problem = error.message
        }
    }
}

private struct GeneralSettings: View {
    let model: AppModel
    @Binding var address: String
    @Binding var problem: String?
    /// Nil while there is no new address.
    let save: (() -> Void)?
    /// Does the work and closes the settings.
    let leave: (() -> Task<Void, Never>?) -> Void
    @State private var asksLogout = false

    private func reload() -> Task<Void, Never>? {
        model.page.reload()
        return nil
    }

    var body: some View {
        Form {
            SettingsNote("Which pebble this \(UIDevice.current.model) belongs to.")
            AddressSection(text: $address, problem: $problem, save: save)
            connection
            account
        }
        .settingsLook("General", isBusy: model.isLeaving)
    }

    private var connection: some View {
        Section {
            SettingsRow("Connection", note: model.device.state.text) {
                if model.device.state == .connected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.moss).accessibilityHidden(true)
                }
            }
            if case .held = model.device.state {
                Button("Connect again", action: model.device.connectAgain)
            }
            // With a new address it is not clear which pebble is meant.
            Button("Reload pebble") { leave(reload) }.disabled(save != nil)
        } footer: {
            Text("The connection is for what you switch on here, such as the calendar.")
        }
        .listRowBackground(Color.card)
    }

    private var account: some View {
        Section {
            Button("Log out", role: .destructive) { asksLogout = true }
                .confirmationDialog(
                    "Log out of pebble on this device?", isPresented: $asksLogout, titleVisibility: .visible
                ) {
                    Button("Log out", role: .destructive) {
                        leave { model.startLeaving() }
                    }
                }
        } footer: {
            Text("Version \(Bundle.main.version)")
        }
        .listRowBackground(Color.card)
    }

}

private struct AddressSection: View {
    @Binding var text: String
    /// What is wrong with the address, or nil.
    @Binding var problem: String?
    let save: (() -> Void)?
    @State private var isGood = false
    @State private var isTesting = false

    init(text: Binding<String>, problem: Binding<String?>, save: (() -> Void)? = nil) {
        (_text, _problem, self.save) = (text, problem, save)
    }

    var body: some View {
        Section {
            TextField("https://my-server.example.ts.net", text: $text)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(test)
                .onChange(of: text) { (problem, isGood) = (nil, false) }
                .accessibilityIdentifier("address")
            if let save { Button("Save", action: save) }
            Button(action: test) {
                HStack {
                    Text("Test connection")
                    Spacer()
                    if isTesting { ProgressView() }
                }
            }
            .disabled(isTesting || text.isEmpty)
            if isGood || problem != nil {
                Label(
                    problem ?? ConnectionCheck.pebble.message,
                    systemImage: isGood ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .foregroundStyle(isGood ? Color.moss : Color.warning)
                .accessibilityIdentifier("result")
            }
        } header: {
            SettingsHeader("Address")
        } footer: {
            Text("Usually its Tailscale name. Your login is sent only to this address.")
        }
        .listRowBackground(Color.card)
    }

    private func test() {
        (problem, isGood) = (nil, false)
        do {
            let address = try ServerAddress(text)
            isTesting = true
            Task {
                let check = await ConnectionCheck.run(address)
                isTesting = false
                (problem, isGood) = check == .pebble ? (nil, true) : (check.message, false)
            }
        } catch {
            problem = error.message
        }
    }
}

private struct EntrySettings: View {
    let model: AppModel
    @Bindable private var settings: Settings
    @State private var lists: [EntryKind: [EntryList]] = [:]

    init(model: AppModel) {
        (self.model, settings) = (model, model.settings)
    }

    var body: some View {
        Form {
            SettingsNote("Pebble sees only what you pick, and only while this app is open.")
            entries(.event)
            entries(.reminder)
            if settings.access.hasEntries {
                Section {
                    SettingsSwitch(
                        "Let pebble make changes", note: "It asks in the chat first. Off: it can only read.",
                        isOn: $settings.access.changes
                    )
                    .onChange(of: settings.access.changes) { model.device.settingsChanged() }
                } header: {
                    SettingsHeader("Changes")
                } footer: {
                    Text(
                        "Events with other people in them are never changed or deleted. "
                            + "In a calendar you share, the others see changes.")
                }
                .listRowBackground(Color.card)
            }
        }
        .settingsLook("Calendar and reminders")
        .task(id: model.allowed) { await loadLists() }
    }

    private func entries(_ kind: EntryKind) -> some View {
        Section {
            SettingsSwitch(
                kind == .event ? "Let pebble see your calendar" : "Let pebble see your reminders",
                note: kind == .event ? "Then pick the calendars." : "Then pick the lists.", isOn: isOn(kind))
            if settings.access.isOn(kind) {
                if model.allowed.entries.contains(kind) {
                    ForEach(lists[kind] ?? []) { list in
                        SettingsSwitch(
                            list.name, note: list.writable ? nil : "Can only be read", isOn: isPicked(kind, list.id))
                    }
                } else {
                    AllowInSettings(what: kind.name)
                }
            }
        } header: {
            SettingsHeader(kind.name)
        }
        .listRowBackground(Color.card)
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

private struct LocationSettings: View {
    let model: AppModel
    @Bindable private var settings: Settings

    init(model: AppModel) {
        (self.model, settings) = (model, model.settings)
    }

    var body: some View {
        Form {
            SettingsNote("Only while the app is in front.")
            Section {
                SettingsSwitch("Let pebble use your location", note: "For places near you.", isOn: isOn)
                if settings.access.location {
                    if model.allowed.location {
                        SettingsSwitch(
                            "Exact position", note: "Off: pebble learns only the area.",
                            isOn: $settings.access.exactLocation)
                    } else {
                        AllowInSettings(what: "Location")
                    }
                }
            } footer: {
                Text(
                    "Without “Exact position” pebble learns only the area. "
                        + "What it learns stays in the chat, for everyone who can read it. You see each use. "
                        + "Apple is asked for places and for the name of the town.")
            }
            .listRowBackground(Color.card)
        }
        .settingsLook("Location")
    }

    private var isOn: Binding<Bool> {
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
}

private struct SiriSettings: View {
    @Bindable var settings: Settings

    var body: some View {
        Form {
            SettingsNote("Also in Spotlight and for the Action button.")
            Section {
                SettingsSwitch(
                    "Let Siri and Shortcuts use pebble", note: "“Ask pebble”, “New chat” and “Voice mode”.",
                    isOn: $settings.shortcuts)
            } footer: {
                Text(
                    "Siri hears the question and the answer. Approvals are only in pebble itself, and what pebble asks you about follows your setting there."
                )
            }
            .listRowBackground(Color.card)
        }
        .settingsLook("Siri and Shortcuts")
    }
}

private struct SharingSettings: View {
    let model: AppModel
    @Bindable private var settings: Settings

    init(model: AppModel) {
        (self.model, settings) = (model, model.settings)
    }

    var body: some View {
        Form {
            SettingsNote("Send pages, text, pictures and files from other apps to pebble.")
            Section {
                SettingsSwitch(
                    "Let the share sheet send to pebble", note: "Each time makes a new chat.", isOn: $settings.sharing
                )
                .onChange(of: settings.sharing) { model.sharingChanged() }
            } footer: {
                Text(
                    "For this, your login is also kept in the keychain of this device. "
                        + "Pictures are sent smaller and without their place.")
            }
            .listRowBackground(Color.card)
        }
        .settingsLook("Share sheet")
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
