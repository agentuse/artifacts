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
        case document(MarkdownDocument)
        case excerpt(String)
        case none
    }

    private var isPage: Bool { ["html", "pdf", "canvas"].contains(entry.type) }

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
                case .some(.document(let document)):
                    MarkdownCardPreview(document: document, size: proxy.size)
                case .some(.excerpt(let text)):
                    Text(text)
                        .font(.ui(.caption, design: .monospaced))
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

/// Makes and keeps card previews. HTML, PDF and canvases are drawn by one
/// offscreen web view, with scripts off for everything an agent wrote, like the
/// web feed's bare-sandbox card iframes. One view at a time keeps a long feed
/// from starting a web process per card.
@MainActor
final class PreviewStore {
    static let shared = PreviewStore()
    private static let excerptLimit = 320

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
        case "canvas":
            guard let image = await snapshotter.snapshotCanvas(client.canvasPreviewURL(entry)) else { return .none }
            return .image(image)
        case "video":
            return await videoFrame(client.storeURL(entry)).map { .image($0) } ?? .none
        case "markdown", "agentuse":
            let url = client.storeURL(entry)
            guard let text = await head(of: url) else { return .none }
            let document = await Task.detached { MarkdownDocument(cardSource: text, base: url) }.value
            return document.blocks.isEmpty ? .none : .document(document)
        case "text":
            guard let text = await head(of: client.storeURL(entry)), !text.isEmpty else { return .none }
            return .excerpt(String(text.prefix(Self.excerptLimit)))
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
    private var runsScripts = false

    func snapshot(_ url: URL) async -> UIImage? {
        await snapshot(url, isCanvas: false)
    }

    /// The board is laid out by the viewer's own page, so that page needs its
    /// scripts. Its frames sit in bare-sandbox iframes, where none can run.
    func snapshotCanvas(_ url: URL) async -> UIImage? {
        await snapshot(url, isCanvas: true)
    }

    private func snapshot(_ url: URL, isCanvas: Bool) async -> UIImage? {
        await acquire()
        defer { release() }
        guard let view = attachedView() else { return nil }
        runsScripts = isCanvas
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
        if isCanvas {
            guard await canvasIsReady(in: view) else { return nil }
        }
        // Let web fonts and images paint before the picture.
        try? await Task.sleep(for: .milliseconds(400))
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(origin: .zero, size: Self.size)
        return try? await view.takeSnapshot(configuration: config)
    }

    /// The page finishes loading before it has fetched the canvas and its frames.
    private func canvasIsReady(in view: WKWebView) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            let ready = try? await view.evaluateJavaScript("document.documentElement.hasAttribute('data-preview-ready')")
            if ready as? Bool == true { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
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
        // The view sits under the status bar or title bar, which would pad and
        // blur the top of every picture.
        view.scrollView.contentInsetAdjustmentBehavior = .never
        if #available(iOS 26.0, macCatalyst 26.0, *) { view.scrollView.topEdgeEffect.isHidden = true }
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

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.allowsContentJavaScript = runsScripts
        decisionHandler(.allow, preferences)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(false) }
}

/// The top of a markdown document as it looks when opened, drawn small, like
/// the web feed's card. It fades out where the card cuts it off.
private struct MarkdownCardPreview: View {
    let document: MarkdownDocument
    let size: CGSize

    private static let scale: CGFloat = Platform.isMac ? 0.62 : 0.46
    private static let inset: CGFloat = 12

    var body: some View {
        MarkdownView(document: document)
            .frame(width: max(0, size.width - Self.inset * 2) / Self.scale, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .scaleEffect(Self.scale, anchor: .topLeading)
            .padding(Self.inset)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.72), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .background(Studio.surface)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
