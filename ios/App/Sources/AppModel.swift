import Foundation
import Observation
import UserNotifications

/// The app's state: which Mac it talks to, and what that Mac's Inbox holds.
/// The Inbox is polled while the app is in front, like the web viewer; a 304
/// costs one request and changes nothing.
@MainActor
@Observable
final class AppModel {
    private static let baseKey = "artifacts.baseURL"
    private static let pollSeconds: UInt64 = 5

    private(set) var client: APIClient?
    private(set) var handbacks: [Handback] = []
    private(set) var loaded = false
    private(set) var error: String?
    private var etag: String?

    /// A handback a notification or link asked to open; the Inbox picks it up.
    var openRequest: String?
    /// The artifact open full screen, from the Artifacts list or a tapped link.
    var openArtifact: FeedEntry?
    /// Why a tapped link didn't open.
    var linkError: String?
    /// The token this iPhone gave the Mac, so Forget can take it back.
    private(set) var pushToken: String? = UserDefaults.standard.string(forKey: "artifacts.pushToken")
    /// Whether the Mac has its APNs key; registering still works without it.
    private(set) var pushConfigured: Bool?
    var pushError: String?

    init() {
        if let saved = UserDefaults.standard.string(forKey: Self.baseKey), let url = URL(string: saved) {
            client = APIClient(base: url)
        }
    }

    // MARK: Connecting

    /// Checks the address answers like a viewer before saving it.
    func connect(to input: String) async throws {
        guard let base = APIClient.baseURL(from: input) else {
            throw APIClient.Failure.server(0, "That doesn't look like an address. Try the one you open the viewer at.")
        }
        let candidate = APIClient(base: base)
        guard let first = try await candidate.handbacks(etag: nil) else { return }
        UserDefaults.standard.set(base.absoluteString, forKey: Self.baseKey)
        client = candidate
        apply(first)
    }

    /// The handback just dismissed, offered back for a few seconds.
    var undoDismiss: Handback?

    func setDismissed(_ handback: Handback, _ dismissed: Bool) async {
        guard let client else { return }
        do {
            try await client.setDismissed(handback, dismissed)
            undoDismiss = dismissed ? handback : nil
            await refresh()
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Push

    func registerPush(token: String) async {
        guard let client else { return }
        do {
            pushConfigured = try await client.registerDevice(token: token)
            pushToken = token
            UserDefaults.standard.set(token, forKey: "artifacts.pushToken")
            pushError = nil
        } catch {
            pushError = error.localizedDescription
        }
    }

    func open(handbackId: String) {
        openArtifact = nil
        openRequest = handbackId
    }

    /// A tapped viewer link. Before the app is connected, the link's own host is
    /// the address: iOS only hands over links to the viewer the app was built for.
    func open(_ url: URL) async {
        guard let link = AppLink(url) else { return }
        if client == nil {
            do { try await connect(to: url.absoluteString) } catch {
                linkError = error.localizedDescription
                return
            }
        }
        switch link {
        case .handback(let id):
            open(handbackId: id)
        case .artifact(let apiPath):
            guard let client else { return }
            do {
                openArtifact = try await client.entry(at: apiPath)
            } catch APIClient.Failure.server(let code, _) where code == 404 {
                linkError = "That artifact is no longer on the Mac."
            } catch {
                linkError = error.localizedDescription
            }
        }
    }

    func forget() async {
        if let client, let pushToken { try? await client.unregisterDevice(token: pushToken) }
        UserDefaults.standard.removeObject(forKey: "artifacts.pushToken")
        pushToken = nil
        UserDefaults.standard.removeObject(forKey: Self.baseKey)
        client = nil
        handbacks = []
        loaded = false
        etag = nil
        error = nil
    }

    // MARK: The Inbox

    func refresh() async {
        guard let client else { return }
        do {
            if let fresh = try await client.handbacks(etag: etag) { apply(fresh) }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Runs until the calling task is cancelled (the view goes away or the app leaves the front).
    func poll() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(nanoseconds: Self.pollSeconds * 1_000_000_000)
        }
    }

    func reply(to handback: Handback, ask: HandbackAsk, optionId: String?, text: String?, steps: [StepResult]? = nil) async throws {
        guard let client else { return }
        try await client.reply(to: handback, ask: ask, optionId: optionId, text: text, steps: steps)
        await refresh()
    }

    private func apply(_ result: (handbacks: [Handback], etag: String?)) {
        handbacks = result.handbacks
        etag = result.etag
        loaded = true
        // The icon badge is what waits on the user, as the Mac sets it in each push.
        UNUserNotificationCenter.current().setBadgeCount(waiting.count)
    }

    // MARK: Groups, in the order the list shows them

    /// Replaced handbacks stay out of the list; a link can still open one.
    var visible: [Handback] { handbacks.filter { $0.state != .superseded } }
    var waiting: [Handback] { visible.filter(\.needsYou) }
    var answered: [Handback] { visible.filter { $0.state == .answered } }
    var done: [Handback] { visible.filter { !$0.needsYou && $0.state != .answered } }
    var ordered: [Handback] { waiting + answered + done }

    func handback(id: String) -> Handback? { handbacks.first { $0.id == id } }

    #if DEBUG
    func setHandbacksForTesting(_ list: [Handback]) {
        handbacks = list
        loaded = true
    }
    #endif
}
