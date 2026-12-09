import SwiftUI

extension EnvironmentValues {
    @Entry var reloadEnabled = true
}

extension View {
    /// The visible screen in a window supplies its Reload command.
    func reloadCommand(enabled: Bool = true, _ reload: @escaping @MainActor () async -> Void) -> some View {
        modifier(ReloadCommandModifier(enabled: enabled, reload: reload))
    }

    /// A full-screen screen with no reload action prevents the covered screen from handling Reload.
    func blocksReloadCommand() -> some View {
        background { ReloadReceiver(action: nil).allowsHitTesting(false) }
    }
}

private struct ReloadCommandModifier: ViewModifier {
    @Environment(\.reloadEnabled) private var environmentEnabled
    @State private var loading = false
    let enabled: Bool
    let reload: @MainActor () async -> Void

    func body(content: Content) -> some View {
        content
            .background {
                if environmentEnabled && enabled && !loading {
                    ReloadReceiver {
                        guard !loading else { return }
                        loading = true
                        Task {
                            await reload()
                            loading = false
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .overlay {
                if loading { ProgressView().allowsHitTesting(false) }
            }
    }
}

/// One lookup governs both the menu's enabled state and the keyboard action.
/// A receiver under a presented screen cannot handle a command for that screen.
@MainActor
enum ReloadCommands {
    private final class WindowObserver: NSObject {
        @objc func keyWindowChanged() { UIMenuSystem.main.setNeedsRebuild() }
    }

    private final class WeakReceiver {
        weak var view: ReloadReceiver.Receiver?
        init(_ view: ReloadReceiver.Receiver) { self.view = view }
    }

    private static var receivers: [WeakReceiver] = []
    private static let windowObserver: WindowObserver = {
        let observer = WindowObserver()
        NotificationCenter.default.addObserver(observer, selector: #selector(WindowObserver.keyWindowChanged),
                                               name: UIWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.addObserver(observer, selector: #selector(WindowObserver.keyWindowChanged),
                                               name: UIWindow.didResignKeyNotification, object: nil)
        return observer
    }()

    fileprivate static func changed(_ receiver: ReloadReceiver.Receiver) {
        _ = windowObserver
        receivers.removeAll { $0.view == nil || $0.view === receiver }
        if receiver.window != nil { receivers.append(WeakReceiver(receiver)) }
        UIMenuSystem.main.setNeedsRebuild()
    }

    private static var keyWindow: UIWindow? {
        _ = windowObserver
        return UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }

    static var keyWindowHasAction: Bool {
        guard let keyWindow else { return false }
        return action(in: keyWindow) != nil
    }

    static func performInKeyWindow() {
        guard let keyWindow else { return }
        action(in: keyWindow)?()
    }

    static func action(in window: UIWindow) -> (() -> Void)? {
        guard let root = window.rootViewController else { return nil }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        return receivers.reversed().compactMap(\.view).first {
            $0.window === window && $0.isDescendant(of: top.view)
        }?.action
    }
}

private struct ReloadReceiver: UIViewRepresentable {
    /// nil marks a presented screen that intentionally has no Reload action.
    let action: (() -> Void)?

    final class Receiver: UIView {
        var action: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            ReloadCommands.changed(self)
        }
    }

    func makeUIView(context: Context) -> Receiver { Receiver() }

    func updateUIView(_ receiver: Receiver, context: Context) {
        let wasEnabled = receiver.action != nil
        receiver.action = action
        if receiver.window != nil && wasEnabled != (action != nil) {
            UIMenuSystem.main.setNeedsRebuild()
        }
    }
}
