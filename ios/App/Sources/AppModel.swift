import Foundation
import Observation
import UIKit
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
    /// Successful manual refreshes ask an open handback's HTML card to reload too.
    private(set) var inboxReloadVersion = 0
    private var etag: String?
    private var handbackRequestID = 0
    private var activeReloadID: Int?

    /// A handback a notification or link asked to open; the Inbox picks it up.
    var openRequest: String?
    /// The screen under the reader stays mounted, including a handback's scroll and drafts.
    struct Reader {
        let entry: FeedEntry
        let apiPath: String
    }
    private(set) var readers: [Reader] = []
    private var linkLoad: Task<Void, Never>?
    /// A project a link asked to show; the Artifacts list filters to it.
    var openProject: String?
    /// Why a tapped link didn't open.
    var linkError: String?
    /// Bumped by a write that changes the feed, so the Artifacts list reloads at once.
    private(set) var feedVersion = 0

    func feedChanged() { feedVersion += 1 }
    /// The token this iPhone gave the Mac, so Forget can take it back.
    private(set) var pushToken: String? = UserDefaults.standard.string(forKey: "artifacts.pushToken")
    /// Whether the Mac has its APNs key; registering still works without it.
    private(set) var pushConfigured: Bool?
    var pushError: String?

    init(client: APIClient? = nil) {
        if let client {
            self.client = client
            return
        }
        if let saved = UserDefaults.standard.string(forKey: Self.baseKey), let url = URL(string: saved) {
            self.client = APIClient(base: url)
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
        handbackRequestID += 1
        activeReloadID = nil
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

    /// Gone for good. No Undo: the confirm before it is the safety.
    func delete(_ handback: Handback) async throws {
        guard let client else { return }
        try await client.deleteHandback(handback)
        if undoDismiss?.id == handback.id { undoDismiss = nil }
        await refresh()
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
        closeReaders()
        openRequest = handbackId
    }

    func read(_ entry: FeedEntry) {
        guard let client else { return }
        linkLoad?.cancel()
        readers.append(Reader(entry: entry, apiPath: client.latestPath(entry)))
    }

    func backFromReader() {
        linkLoad?.cancel()
        if !readers.isEmpty { readers.removeLast() }
    }

    func closeReaders() {
        linkLoad?.cancel()
        readers.removeAll()
    }

    /// A tapped viewer link. Before the app is connected, the link's own host is
    /// the address: iOS only hands over links to the viewer the app was built for.
    func open(_ url: URL) async {
        let server = client?.base ?? url
        guard let link = AppLink(url, server: server) else {
            // A viewer page the app has no screen for still opens, in the browser.
            if url.scheme == AppLink.scheme {
                linkError = "The app can't open that link."
            } else {
                await UIApplication.shared.open(url)
            }
            return
        }
        if client == nil {
            guard url.scheme != AppLink.scheme else {
                linkError = "Connect to the viewer first, then open the link again."
                return
            }
            do { try await connect(to: url.absoluteString) } catch {
                linkError = error.localizedDescription
                return
            }
        }
        open(link)
    }

    func open(_ link: AppLink) {
        linkLoad?.cancel()
        switch link {
        case .handback(let id):
            open(handbackId: id)
        case .project(let id):
            closeReaders()
            openProject = id
        case .artifact(let apiPath):
            guard let client else { return }
            linkLoad = Task {
                do {
                    let entry = try await client.entry(at: apiPath)
                    guard !Task.isCancelled else { return }
                    readers.append(Reader(entry: entry, apiPath: apiPath))
                } catch {
                    guard !Task.isCancelled else { return }
                    if case APIClient.Failure.server(404, _) = error {
                        linkError = "That artifact is no longer on the Mac."
                    } else {
                        linkError = error.localizedDescription
                    }
                }
            }
        }
    }

    func forget() async {
        handbackRequestID += 1
        activeReloadID = nil
        closeReaders()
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

    /// User refreshes bypass the poll's ETag and also redraw the selected HTML card.
    func refresh(force: Bool = false) async {
        guard let client else { return }
        handbackRequestID += 1
        let requestID = handbackRequestID
        if force { activeReloadID = requestID }
        defer { if activeReloadID == requestID { activeReloadID = nil } }
        do {
            let fresh = try await client.handbacks(etag: force ? nil : etag)
            guard handbackRequestID == requestID else { return }
            if let fresh { apply(fresh) }
            error = nil
            if force { inboxReloadVersion += 1 }
        } catch {
            guard handbackRequestID == requestID else { return }
            // Leaving the front (or a system prompt) cancels the poll; that isn't a failure to show.
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            self.error = error.localizedDescription
        }
    }

    /// Runs until the calling task is cancelled (the view goes away or the app leaves the front).
    func poll() async {
        while !Task.isCancelled {
            if activeReloadID == nil { await refresh() }
            try? await Task.sleep(nanoseconds: Self.pollSeconds * 1_000_000_000)
        }
    }

    func reply(to handback: Handback, answers: [[String: Any]]) async throws {
        guard let client else { return }
        try await client.reply(to: handback, answers: answers)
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

    /// The list as the chosen grouping draws it, the same three ways as the web Inbox.
    func sections(_ grouping: InboxGrouping, now: Date = .now, calendar: Calendar = .current) -> [InboxSection] {
        switch grouping {
        case .status:
            return [
                InboxSection(id: "needs", title: "Needs you", items: waiting),
                InboxSection(id: "answered", title: "You answered", items: answered),
                InboxSection(id: "done", title: "Done", items: done, folds: true),
            ].filter { !$0.items.isEmpty }
        case .project:
            return Self.grouped(byUpdated) { $0.projectName.isEmpty ? "No project" : $0.projectName }
        case .updated:
            return Self.grouped(byUpdated) { Self.dayLabel($0.updatedAt, now: now, calendar: calendar) }
        }
    }

    private var byUpdated: [Handback] { visible.sorted { $0.updatedAt > $1.updatedAt } }

    /// Groups in the order their first member appears, so the newest group leads.
    private static func grouped(_ list: [Handback], by key: (Handback) -> String) -> [InboxSection] {
        var sections: [InboxSection] = []
        for handback in list {
            let title = key(handback)
            if let i = sections.firstIndex(where: { $0.title == title }) {
                sections[i].items.append(handback)
            } else {
                sections.append(InboxSection(id: title, title: title, items: [handback]))
            }
        }
        return sections
    }

    private static func dayLabel(_ date: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ...0: return "Today"
        case 1: return "Yesterday"
        case 2..<7: return "This week"
        default: return "Earlier"
        }
    }

    #if DEBUG
    func setHandbacksForTesting(_ list: [Handback]) {
        handbacks = list
        loaded = true
    }
    #endif
}

enum InboxGrouping: String, CaseIterable, Identifiable {
    case status, project, updated
    var id: Self { self }
    var label: String {
        switch self {
        case .status: "Status"
        case .project: "Project"
        case .updated: "Updated"
        }
    }
}

struct InboxSection: Identifiable {
    let id: String
    let title: String
    var items: [Handback]
    /// Status view only: Done shows its first few behind "Show more".
    var folds = false
}
