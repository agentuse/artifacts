import SwiftUI
import UserNotifications

/// Push notifications come from the user's Mac (it holds the APNs key), not a
/// server of ours. The app asks iOS for a device token and hands it to the Mac;
/// a tapped notification opens its handback.
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var model: AppModel?
    /// Kept until the model is wired up, in case iOS answers first.
    private var pendingToken: String?

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        let reload = UIKeyCommand(title: "Reload", action: #selector(reloadArtifacts(_:)),
                                  input: "r", modifierFlags: .command)
        reload.wantsPriorityOverSystemBehavior = true
        builder.insertChild(UIMenu(options: .displayInline, children: [reload]), atStartOfMenu: .view)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(reloadArtifacts(_:)) { return ReloadCommands.keyWindowHasAction }
        return super.canPerformAction(action, withSender: sender)
    }

    override func validate(_ command: UICommand) {
        if command.action == #selector(reloadArtifacts(_:)) {
            command.attributes = ReloadCommands.keyWindowHasAction ? [] : .disabled
        } else {
            super.validate(command)
        }
    }

    @objc private func reloadArtifacts(_ sender: UIKeyCommand) {
        ReloadCommands.performInKeyWindow()
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func attach(_ model: AppModel) {
        self.model = model
        if let token = pendingToken {
            pendingToken = nil
            Task { @MainActor in await model.registerPush(token: token) }
        }
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        guard let model else { pendingToken = token; return }
        Task { @MainActor in await model.registerPush(token: token) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { @MainActor in self.model?.pushError = error.localizedDescription }
    }

    /// In the app the Inbox already shows it; a banner still says what arrived.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = response.notification.request.content.userInfo["hb"] as? String else { return }
        await MainActor.run { model?.open(handbackId: id) }
    }
}

enum PushPermission {
    /// iOS only shows its prompt once; later calls return the stored answer.
    @MainActor
    static func request() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        if granted { UIApplication.shared.registerForRemoteNotifications() }
        return granted
    }

    static func status() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}
