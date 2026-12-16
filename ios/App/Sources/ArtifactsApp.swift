import AVFoundation
import SwiftUI

@main
struct ArtifactsApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    init() {
        // The default category is silenced by the ring/silent switch, so videos played without sound.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        Studio.styleUIKit()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(Studio.ink)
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
            // No system toolbar: the app draws its own header (MacHeader),
            // so the window's top strip is part of the app, not a white band.
            scene.titlebar?.toolbar = nil
        }
        #endif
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
            .environment(\.openURL, openContentLink)
            .fullScreenCover(isPresented: Binding(
                get: { !model.readers.isEmpty },
                set: { if !$0 { model.closeReaders() } }
            )) {
                if let reader = model.readers.last, let client = model.client {
                    ArtifactView(entry: reader.entry, client: client, apiPath: reader.apiPath,
                                 back: model.backFromReader, onPinChange: model.feedChanged)
                        .id(reader.apiPath)
                        .environment(\.openURL, openContentLink)
                        .modifier(LinkErrorAlert(model: model, inReader: true))
                }
            }
            // Viewer links the app is associated with (universal links).
            .onOpenURL { url in
                if AppLink.isInstallCheck(url) { return }
                Task { await model.open(url) }
            }
            .onChange(of: model.openRequest, initial: true) { _, id in
                if id != nil { tab = .inbox }
            }
            .onChange(of: model.openProject, initial: true) { _, id in
                if id != nil { tab = .artifacts }
            }
            .modifier(LinkErrorAlert(model: model, inReader: false))
    }

    private var openContentLink: OpenURLAction {
        OpenURLAction { url in
            guard let server = model.client?.base, let link = AppLink(url, server: server) else { return .systemAction }
            model.open(link)
            return .handled
        }
    }

    @ViewBuilder private var content: some View {
        if model.client == nil {
            ConnectView()
        } else {
            tabs
            // Polling only while the app is in front; leaving cancels the task.
            .task(id: scenePhase == .active) {
                if scenePhase == .active { await model.poll() }
            }
            // Asked once connected, so the prompt follows the first look at the
            // Inbox. iOS only shows it once; after that this just re-registers,
            // which keeps the Mac's copy of the token current.
            .task { _ = await PushPermission.request() }
        }
    }

    // A hidden tab can already be mounted. Hand it the request once it is selected.
    private var inbox: some View {
        InboxView(openRequest: tab == .inbox ? model.openRequest : nil)
    }

    private var feed: some View {
        FeedView(openProject: tab == .artifacts ? model.openProject : nil)
    }

    @ViewBuilder private var tabs: some View {
        if Platform.isMac {
            VStack(spacing: 0) {
                MacHeader(tab: $tab, waiting: model.waiting.count)
                // All three stay alive, so switching keeps the open handback and scroll.
                ZStack {
                    page(.inbox) { inbox }
                    page(.artifacts) { feed }
                    page(.settings) { SettingsView() }
                }
            }
            // The whole stack starts at the window's top edge: the header sits in
            // the hidden title bar beside the window buttons, and the pages start
            // right under it. Ignoring the inset on the header alone left a
            // title-bar-high blank band between the header and the pages.
            .ignoresSafeArea(.container, edges: .top)
        } else {
            TabView(selection: $tab) {
                SwiftUI.Tab("Inbox", systemImage: "tray", value: Tab.inbox) {
                    inbox
                        .environment(\.reloadEnabled, tab == .inbox && model.readers.isEmpty)
                }
                .badge(model.waiting.count)
                SwiftUI.Tab("Artifacts", systemImage: "square.grid.2x2", value: Tab.artifacts) {
                    feed
                        .environment(\.reloadEnabled, tab == .artifacts && model.readers.isEmpty)
                }
                SwiftUI.Tab("Settings", systemImage: "gearshape", value: Tab.settings) {
                    SettingsView()
                        .environment(\.reloadEnabled, tab == .settings && model.readers.isEmpty)
                }
            }
            .tabViewStyle(.sidebarAdaptable)
        }
    }

    private func page(_ value: Tab, @ViewBuilder _ view: () -> some View) -> some View {
        view()
            .environment(\.reloadEnabled, tab == value && model.readers.isEmpty)
            .opacity(tab == value ? 1 : 0)
            .allowsHitTesting(tab == value)
            .accessibilityHidden(tab != value)
    }
}

private struct LinkErrorAlert: ViewModifier {
    let model: AppModel
    let inReader: Bool

    func body(content: Content) -> some View {
        content.alert("Couldn't open the link", isPresented: Binding(
            get: { model.linkError != nil && inReader == !model.readers.isEmpty },
            set: { if !$0 { model.linkError = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(model.linkError ?? "")
        }
    }
}

/// The Mac window's top strip, drawn by the app: the three places centred
/// on the window buttons' line, like a Mac app's own toolbar. Replaces the
/// system title bar, which drew a white band over the grey list and floated
/// the tabs in it as a separate pill.
struct MacHeader: View {
    @Binding var tab: RootView.Tab
    let waiting: Int
    private static let titleBar: CGFloat = 28

    var body: some View {
        HStack(spacing: 4) {
            item(.inbox, "Inbox", "tray", key: "1", badge: waiting)
            item(.artifacts, "Artifacts", "square.grid.2x2", key: "2")
            item(.settings, "Settings", "gearshape", key: "3")
        }
        // Centred in the window, on the window buttons' line.
        .frame(maxWidth: .infinity)
        // On the line of the close, minimise and zoom buttons, which sit
        // centred in the hidden 28pt title bar, and clear of them.
        .frame(height: Self.titleBar)
        .padding(.horizontal, 80)
        .padding(.top, 2)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Studio.ground)
        .overlay(alignment: .bottom) { Studio.line.frame(height: 1) }
    }

    private func item(_ value: RootView.Tab, _ title: String, _ icon: String, key: KeyEquivalent, badge: Int = 0) -> some View {
        let selected = tab == value
        return Button { tab = value } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.ui(.subheadline).weight(.semibold))
                Text(title).font(.ui(.callout).weight(selected ? .semibold : .medium))
                if badge > 0 {
                    Text("\(badge)")
                        .font(.ui(.footnote).weight(.bold).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .foregroundStyle(Studio.onFill)
                        .background(Studio.wait, in: Capsule())
                }
            }
            .foregroundStyle(selected ? Studio.onFill : Studio.slate)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(selected ? Studio.fill : .clear, in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(key, modifiers: .command)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
