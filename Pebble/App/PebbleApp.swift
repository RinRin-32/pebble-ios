import AppIntents
import SwiftUI
import UIKit

@main
struct PebbleApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            let model = AppModel.main
            RootView(model: model)
                .onChange(of: phase, initial: true) { model.phaseChanged(phase) }
                .onReceive(NotificationCenter.default.publisher(for: .openSettings)) { _ in
                    model.showsSettings = true
                }
        }
    }
}

struct RootView: View {
    @Bindable var model: AppModel
    @Bindable private var page: PebblePage

    init(model: AppModel) {
        self.model = model
        page = model.page
    }

    var body: some View {
        if model.settings.address == nil {
            WelcomeView(model: model)
        } else {
            pebble
                .sheet(isPresented: $model.showsSettings) { SettingsView(model: model) }
        }
    }

    private var pebble: some View {
        ZStack(alignment: .topTrailing) {
            Color("Background").ignoresSafeArea()
            WebView(view: model.page.view)
                .id(ObjectIdentifier(model.page.view))
                .ignoresSafeArea()
                .sheet(item: $page.popup, content: popup)
            if model.page.couldNotLogOut {
                ContentUnavailableView(
                    "Could not log out", systemImage: "exclamationmark.triangle",
                    description: Text("Close pebble and open it again.")
                )
                .background(Color("Background"))
            } else if let problem = model.page.problem {
                ProblemView(problem: problem, retry: model.page.reload) { model.showsSettings = true }
            } else if !model.page.hasMenu {
                Button("App settings", systemImage: "gearshape") { model.showsSettings = true }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .padding(12)
                    .background(.regularMaterial, in: .circle)
                    .padding(.trailing, 12)
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                Label(notice, systemImage: "location.fill")
                    .font(.footnote)
                    .padding(10)
                    .background(.regularMaterial, in: .capsule)
                    .padding(.bottom, 120)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.default, value: model.notice)
        .sheet(item: $page.savedFile) { ShareSheet(file: $0.url).presentationDetents([.medium, .large]) }
        .preferredColorScheme(
            model.page.theme == "light" ? .light : model.page.theme == "dark" ? .dark : nil)
    }

    private func popup(_ popup: PebblePage.Popup) -> some View {
        NavigationStack {
            WebView(view: popup.view)
                .ignoresSafeArea(edges: .bottom)
                .toolbar { Button("Done") { model.page.popup = nil } }
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct ProblemView: View {
    let problem: ConnectionCheck
    let retry: () -> Void
    let settings: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("pebble is not reachable", systemImage: "wifi.exclamationmark")
        } description: {
            Text(problem.message)
        } actions: {
            Button("Try again", action: retry).buttonStyle(.borderedProminent)
            Button("Settings", action: settings)
        }
        .background(Color("Background"))
    }
}

extension Notification.Name {
    static let openSettings = Notification.Name("openSettings")
}

/// Gives the shortcuts their model, and opens "Settings" from the menu of the app's icon.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        let model = AppModel.main
        AppDependencyManager.shared.add(dependency: model)
        return true
    }

    func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = SceneDelegate.self
        if options.shortcutItem != nil {
            Task { NotificationCenter.default.post(name: .openSettings, object: nil) }
        }
        return config
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ scene: UIWindowScene, performActionFor item: UIApplicationShortcutItem) async -> Bool {
        NotificationCenter.default.post(name: .openSettings, object: nil)
        return true
    }
}
