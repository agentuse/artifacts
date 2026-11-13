import Foundation
import Observation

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

    func forget() {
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

    func reply(to handback: Handback, ask: HandbackAsk, optionId: String?, text: String?) async throws {
        guard let client else { return }
        try await client.reply(to: handback, ask: ask, optionId: optionId, text: text)
        await refresh()
    }

    private func apply(_ result: (handbacks: [Handback], etag: String?)) {
        handbacks = result.handbacks
        etag = result.etag
        loaded = true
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
