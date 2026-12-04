import AVFoundation
import SwiftUI
import WebKit

/// The Artifacts list as cards: a preview of each artifact above its title,
/// like the web feed's grid. Previews are drawn once per entry id (an id names
/// one immutable revision) and kept in memory, so scrolling back costs nothing.
struct FeedCardGrid<Actions: View>: View {
    let sections: [(title: String, entries: [FeedEntry])]
    let client: APIClient
    let open: (FeedEntry) -> Void
    @ViewBuilder let actions: (FeedEntry) -> Actions

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: Platform.isMac ? 230 : 160), spacing: 14, alignment: .top)]
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 22) {
            ForEach(sections, id: \.title) { section in
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(section.title)
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(section.entries) { entry in
                            Button { open(entry) } label: { FeedCard(entry: entry, client: client) }
                                .buttonStyle(.plain)
                                .contextMenu { actions(entry) }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: Platform.isMac ? 1100 : .infinity)
        .frame(maxWidth: .infinity)
    }
}

struct FeedCard: View {
    let entry: FeedEntry
    let client: APIClient

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ArtifactPreview(entry: entry, client: client)
                .frame(maxWidth: .infinity)
                .aspectRatio(4 / 3, contentMode: .fit)
                .background(Studio.wash)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: Studio.radius - 1, topTrailingRadius: Studio.radius - 1))
                .overlay(alignment: .bottom) { Studio.line.frame(height: 1) }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.ui(.subheadline).weight(.semibold))
                    .foregroundStyle(Studio.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text("\(entry.projectName) · \(entry.submittedAt.shortAge)")
                    .font(.ui(.caption))
                    .foregroundStyle(Studio.mute)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .studioCard()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// What the card shows above the title. Loaded when the card first appears.
struct ArtifactPreview: View {
    let entry: FeedEntry
    let client: APIClient
    @State private var preview: Preview?

    enum Preview {
        case image(UIImage)
        case excerpt(String, mono: Bool)
        case none
    }

    private var isPage: Bool { entry.type == "html" || entry.type == "pdf" }

    var body: some View {
        GeometryReader { proxy in
            Group {
                if entry.purgedAt != nil {
                    Text("Deleted to free space")
                        .font(.ui(.footnote))
                        .foregroundStyle(Studio.mute)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                } else {
                switch preview {
                case .some(.image(let image)):
                    if isPage {
                        // Pages are read from the top.
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                    } else {
                        // The whole photo or frame, over a blurred copy: a cropped
                        // portrait video lost its title card's words.
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .background {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: proxy.size.width, height: proxy.size.height)
                                    .clipped()
                                    .blur(radius: 18)
                                    .opacity(0.6)
                            }
                    }
                case .some(.excerpt(let text, let mono)):
                    Text(text)
                        .font(mono ? .ui(.caption, design: .monospaced) : .ui(.caption))
                        .foregroundStyle(Studio.slate)
                        .padding(12)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                case .some(.none):
                    TypeTile(type: entry.type)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                case .none:
                    Color.clear
                }
                }
            }
            .clipped()
        }
        .task(id: entry.id) {
            guard entry.purgedAt == nil else { return }
            preview = await PreviewStore.shared.preview(for: entry, client: client)
        }
    }
}

/// Makes and keeps card previews. HTML and PDF are drawn by one offscreen web
/// view with scripts off, like the web feed's bare-sandbox card iframes: a
/// preview should never run anything, and one view at a time keeps a long
/// feed from starting a web process per card.
@MainActor
final class PreviewStore {
    static let shared = PreviewStore()

    private var done: [String: ArtifactPreview.Preview] = [:]
    private var pending: [String: Task<ArtifactPreview.Preview, Never>] = [:]
    private let snapshotter = PageSnapshotter()

    func preview(for entry: FeedEntry, client: APIClient) async -> ArtifactPreview.Preview {
        if let found = done[entry.id] { return found }
        if let running = pending[entry.id] { return await running.value }
        let task = Task { await make(entry, client: client) }
        pending[entry.id] = task
        let result = await task.value
        pending[entry.id] = nil
        done[entry.id] = result
        return result
    }

    private func make(_ entry: FeedEntry, client: APIClient) async -> ArtifactPreview.Preview {
        switch entry.type {
        case "png", "jpg", "webp":
            let url = client.url("/api/preview/\(entry.id)?w=480")
            guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) else { return .none }
            return .image(image)
        case "html", "pdf":
            guard let image = await snapshotter.snapshot(client.storeURL(entry)) else { return .none }
            return .image(image)
        case "video":
            return await videoFrame(client.storeURL(entry)).map { .image($0) } ?? .none
        case "markdown", "agentuse", "text":
            guard let text = await head(of: client.storeURL(entry)) else { return .none }
            let excerpt = entry.type == "text" ? String(text.prefix(Excerpt.limit)) : Excerpt.of(markdown: text)
            return excerpt.isEmpty ? .none : .excerpt(excerpt, mono: entry.type == "text")
        default:
            return .none
        }
    }

    /// The start of the file only: the store serves byte ranges, and a card shows a few lines.
    private func head(of url: URL) async -> String? {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-16383", forHTTPHeaderField: "Range")
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Half a second in, as the web card does, so it isn't a black first frame.
    private func videoFrame(_ url: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        guard let (image, _) = try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// One hidden web view that loads a page, waits for it to finish, and takes a
/// picture of its top. Requests queue, so only one page renders at a time.
@MainActor
final class PageSnapshotter: NSObject, WKNavigationDelegate {
    private static let size = CGSize(width: 420, height: 315)
    private var view: WKWebView?
    private var queue: [CheckedContinuation<Void, Never>] = []
    private var busy = false
    private var loaded: CheckedContinuation<Bool, Never>?

    func snapshot(_ url: URL) async -> UIImage? {
        await acquire()
        defer { release() }
        guard let view = attachedView() else { return nil }
        let finished = await withCheckedContinuation { continuation in
            loaded = continuation
            view.load(URLRequest(url: url))
            // A page that never finishes must not hold up every card behind it.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                if self?.loaded != nil { self?.view?.stopLoading(); self?.finish(false) }
            }
        }
        guard finished else { return nil }
        // Let web fonts and images paint before the picture.
        try? await Task.sleep(for: .milliseconds(400))
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(origin: .zero, size: Self.size)
        return try? await view.takeSnapshot(configuration: config)
    }

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { queue.append($0) }
    }

    private func release() {
        if queue.isEmpty { busy = false } else { queue.removeFirst().resume() }
    }

    /// WebKit only paints a view that is in a window, so it sits behind the app's content.
    private func attachedView() -> WKWebView? {
        if let view { return view }
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first
        guard let window else { return nil }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: CGRect(origin: .zero, size: Self.size), configuration: config)
        view.navigationDelegate = self
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        window.insertSubview(view, at: 0)
        self.view = view
        return view
    }

    private func finish(_ ok: Bool) {
        loaded?.resume(returning: ok)
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(false) }
}

/// Readable prose from markdown for a card, as the web feed's excerptOf does:
/// frontmatter, code, images, tags and headings dropped (the card already
/// shows the title), links kept as their text.
enum Excerpt {
    static let limit = 320

    static func of(markdown raw: String) -> String {
        var body = raw
        if body.hasPrefix("---"), let end = body.range(of: "\n---", range: body.index(body.startIndex, offsetBy: 3)..<body.endIndex) {
            body = String(body[end.upperBound...])
        }
        body = body
            .replacingOccurrences(of: "```[\\s\\S]*?```", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "!\\[[^\\]]*\\]\\([^)]*\\)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let isHeading = { (line: Substring) in line.range(of: "^\\s{0,3}#{1,6}\\s+", options: .regularExpression) != nil }
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
        var text = clean(lines.filter { !isHeading($0) }.joined(separator: "\n"))
        // A doc that is almost all headings would leave nothing: keep their words then.
        if text.isEmpty { text = clean(body.replacingOccurrences(of: "(?m)^\\s{0,3}#{1,6}\\s+", with: "", options: .regularExpression)) }
        return text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "[*_`>|]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
