import AVFoundation
import SwiftUI

@main
struct ArtifactsApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    init() {
        // The default category is silenced by the ring/silent switch, so videos played without sound.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(Theme.accent)
                .font(.ui(.body))
                .onAppear {
                    delegate.attach(model)
                    Platform.hideMacWindowTitle()
                }
        }
    }
}

enum Platform {
    static let isMac = ProcessInfo.processInfo.isMacCatalystApp

    /// The Mac window's title bar repeated "Artifacts" above the sidebar.
    static func hideMacWindowTitle() {
        #if targetEnvironment(macCatalyst)
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.titlebar?.titleVisibility = .hidden
        }
        #endif
    }
}

extension View {
    /// The Mac gets tabs in the toolbar: three destinations don't earn a
    /// sidebar column. Elsewhere a sidebar where there's room (iPad, iPhone
    /// Duo open), a tab bar on a phone.
    @ViewBuilder func rootTabStyle() -> some View {
        if Platform.isMac {
            tabViewStyle(.tabBarOnly)
        } else {
            tabViewStyle(.sidebarAdaptable)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    /// Reopens where you left off, which matters on the Mac where the app stays open.
    @AppStorage("artifacts.tab") private var tab: Tab = .inbox

    enum Tab: String, Hashable { case inbox, artifacts, settings }

    var body: some View {
        content
            // Viewer links the app is associated with (universal links).
            .onOpenURL { url in Task { await model.open(url) } }
            .alert("Couldn't open the link", isPresented: Binding(
                get: { model.linkError != nil },
                set: { if !$0 { model.linkError = nil } }
            )) {
                Button("OK") {}
            } message: {
                Text(model.linkError ?? "")
            }
    }

    @ViewBuilder private var content: some View {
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
            .rootTabStyle()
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
            .onChange(of: model.openArtifact) { _, entry in
                if entry != nil { tab = .artifacts }
            }
        }
    }
}
