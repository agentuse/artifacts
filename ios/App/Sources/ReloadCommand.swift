import SwiftUI

extension EnvironmentValues {
    @Entry var reloadEnabled = true
}

extension View {
    /// Only the visible tab (or the reader covering it) handles the window's command.
    func reloadCommand(_ reload: @escaping @MainActor () async -> Void) -> some View {
        modifier(ReloadCommandModifier(reload: reload))
    }
}

private struct ReloadCommandModifier: ViewModifier {
    @Environment(\.reloadEnabled) private var enabled
    @State private var loading = false
    let reload: @MainActor () async -> Void

    func body(content: Content) -> some View {
        content
            .background {
                if enabled {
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

extension UIWindow {
    @objc func reloadArtifacts(_ sender: UIKeyCommand) {
        NotificationCenter.default.post(name: .reloadArtifacts, object: self)
    }
}

private extension Notification.Name {
    static let reloadArtifacts = Notification.Name("artifacts.reload")
}

private struct ReloadReceiver: UIViewRepresentable {
    let action: () -> Void

    final class Receiver: UIView {
        var action: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: .reloadArtifacts, object: nil)
            if let window {
                center.addObserver(self, selector: #selector(receive), name: .reloadArtifacts, object: window)
            }
        }

        @objc private func receive() { action?() }
    }

    func makeUIView(context: Context) -> Receiver { Receiver() }
    func updateUIView(_ receiver: Receiver, context: Context) { receiver.action = action }
}
