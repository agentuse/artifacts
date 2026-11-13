import SwiftUI

@main
struct ArtifactsApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(Theme.accent)
                .onAppear { delegate.attach(model) }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: Tab = .inbox

    enum Tab: Hashable { case inbox, artifacts, settings }

    var body: some View {
        if model.client == nil {
            ConnectView()
        } else {
            TabView(selection: $tab) {
                SwiftUI.Tab("Inbox", systemImage: "tray", value: Tab.inbox) {
                    InboxView()
                }
                .badge(model.waiting.count)
                SwiftUI.Tab("Artifacts", systemImage: "square.grid.2x2", value: Tab.artifacts) {
                    FeedView()
                }
                SwiftUI.Tab("Settings", systemImage: "gearshape", value: Tab.settings) {
                    SettingsView()
                }
            }
            // A sidebar where there's room (iPad, iPhone Duo open), a tab bar elsewhere.
            .tabViewStyle(.sidebarAdaptable)
            // Polling only while the app is in front; leaving cancels the task.
            .task(id: scenePhase == .active) {
                if scenePhase == .active { await model.poll() }
            }
            // Asked once connected, so the prompt follows the first look at the
            // Inbox. iOS only shows it once; after that this just re-registers,
            // which keeps the Mac's copy of the token current.
            .task { _ = await PushPermission.request() }
            .onChange(of: model.openRequest) { _, id in
                if id != nil { tab = .inbox }
            }
        }
    }
}
