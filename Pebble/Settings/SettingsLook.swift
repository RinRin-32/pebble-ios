import SwiftUI
import UIKit

// The look the settings share with the Mac app, made of the lists, switches and text
// sizes of iOS.

extension Color {
    static let moss = adaptive(light: 0x4F6F37, dark: 0x8FB06B)
    static let page = adaptive(light: 0xF7F8F3, dark: 0x0E1013)
    static let card = adaptive(light: 0xFFFFFF, dark: 0x15181C)
    static let warning = adaptive(light: 0x9A5B00, dark: 0xF0B050)

    private static func adaptive(light: Int, dark: Int) -> Color {
        Color(
            uiColor: UIColor { traits in
                let hex = traits.userInterfaceStyle == .dark ? dark : light
                let part = { (shift: Int) in CGFloat(hex >> shift & 0xFF) / 255 }
                return UIColor(red: part(16), green: part(8), blue: part(0), alpha: 1)
            })
    }
}

extension View {
    func settingsLook(_ title: String, isBusy: Bool = false) -> some View {
        scrollContentBackground(.hidden)
            .background(Color.page)
            .disabled(isBusy)
            .interactiveDismissDisabled(isBusy)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { if isBusy { ProgressView() } }
    }
}

/// The first part of a page: what it is for. It scrolls away with the rest.
struct SettingsNote: View {
    private let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Section {
            Text(text).font(.subheadline).foregroundStyle(.secondary)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        }
        .listSectionSpacing(.compact)
    }
}

struct SettingsHeader: View {
    private let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(.headline).foregroundStyle(Color.primary).textCase(nil)
    }
}

/// A title, one line about it, and what is on the right.
struct SettingsRow<Control: View>: View {
    private let title: String
    private let note: String?
    private let control: Control

    init(_ title: String, note: String? = nil, @ViewBuilder control: () -> Control) {
        (self.title, self.note, self.control) = (title, note, control())
    }

    var body: some View {
        HStack {
            SettingsText(title: title, note: note)
            Spacer()
            control
        }
        .accessibilityElement(children: .combine)
    }
}

struct SettingsSwitch: View {
    private let title: String
    private let note: String?
    @Binding private var isOn: Bool

    init(_ title: String, note: String? = nil, isOn: Binding<Bool>) {
        (self.title, self.note, _isOn) = (title, note, isOn)
    }

    var body: some View {
        Toggle(isOn: $isOn) { SettingsText(title: title, note: note) }
            .tint(.moss)
            .accessibilityLabel(title)
            .accessibilityHint(note ?? "")
    }
}

private struct SettingsText: View {
    let title: String
    let note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Names of calendars and lists are not keys for a translation.
            Text(verbatim: title)
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
        }
    }
}

/// iOS asks only once. After a no, only its own settings help.
struct AllowInSettings: View {
    let what: String
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            openURL(URL(string: UIApplication.openSettingsURLString)!)
        } label: {
            Label("Allow \(what) in iOS Settings", systemImage: "exclamationmark.circle.fill")
                .foregroundStyle(Color.warning)
        }
    }
}
