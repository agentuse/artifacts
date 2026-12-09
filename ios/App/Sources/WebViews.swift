import SwiftUI
import WebKit

/// A handback's card visual: the sanitized page from /api/handbacks/:id/card,
/// with scripts off, no stored data, and its own height so the handback
/// scrolls as one page. Links use the app's shared URL routing.
struct CardWebView: UIViewRepresentable {
    @Environment(\.openURL) private var openURL
    let url: URL
    var reloadID = 0
    @Binding var height: CGFloat
    /// The detail overlays its spinner while keeping the previous page visible.
    @Binding var loaded: Bool
    @Binding var loadError: String?

    func makeCoordinator() -> Coordinator {
        Coordinator(height: $height, loaded: $loaded, loadError: $loadError,
                    scope: url, reloadID: reloadID, openURL: openURL)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.scrollView.backgroundColor = .clear
        view.navigationDelegate = context.coordinator
        context.coordinator.observe(view)
        context.coordinator.load(view, url: url)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.openURL = openURL
        if context.coordinator.scope != url || context.coordinator.reloadID != reloadID {
            context.coordinator.scope = url
            context.coordinator.reloadID = reloadID
            context.coordinator.load(view, url: url)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private var height: Binding<CGFloat>
        private var loaded: Binding<Bool>
        private var loadError: Binding<String?>
        private var observation: NSKeyValueObservation?
        private var navigation: WKNavigation?
        private var rejectedResponse = false
        var scope: URL
        var reloadID: Int
        var openURL: OpenURLAction

        init(height: Binding<CGFloat>, loaded: Binding<Bool>, loadError: Binding<String?>,
             scope: URL, reloadID: Int, openURL: OpenURLAction) {
            self.height = height
            self.loaded = loaded
            self.loadError = loadError
            self.scope = scope
            self.reloadID = reloadID
            self.openURL = openURL
        }

        func load(_ view: WKWebView, url: URL) {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            rejectedResponse = false
            navigation = view.load(request)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            if navigation === self.navigation { loaded.wrappedValue = false }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard navigation === self.navigation else { return }
            loaded.wrappedValue = true
            loadError.wrappedValue = nil
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            fail(navigation, error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            fail(navigation, error)
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            if response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
                rejectedResponse = true
                loaded.wrappedValue = true
                loadError.wrappedValue = "The Mac answered \(http.statusCode) while loading the visual."
                return .cancel
            }
            return .allow
        }

        private func fail(_ navigation: WKNavigation, _ error: Error) {
            guard navigation === self.navigation else { return }
            if (error as? URLError)?.code == .cancelled { return }
            if rejectedResponse { return }
            loaded.wrappedValue = true
            loadError.wrappedValue = error.localizedDescription
        }

        func observe(_ view: WKWebView) {
            // With scripts off the page can't report its height; the scroll
            // view's content size is the page's laid-out size.
            observation = view.scrollView.observe(\.contentSize, options: [.initial, .new]) { [weak self] scroll, _ in
                let next = ceil(scroll.contentSize.height)
                DispatchQueue.main.async {
                    guard let self, next > 0, abs(self.height.wrappedValue - next) > 0.5 else { return }
                    self.height.wrappedValue = next
                }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if action.navigationType != .linkActivated {
                return AppLink.sameServer(url, scope) ? .allow : .cancel
            }
            if sameDocument(url, action.sourceFrame.request.url ?? scope) { return .allow }
            if ["http", "https", "mailto", AppLink.scheme].contains(url.scheme?.lowercased() ?? "") {
                openURL(url)
            }
            return .cancel
        }
    }
}

/// An artifact opened full screen: the stored file the viewer serves, which
/// for HTML is already sanitized and carries its CSP. Navigation stays inside
/// this artifact's stored files; any other link opens in Safari. A new url is
/// the next revision: it loads with the page's scroll position in `#sy=&sx=`,
/// which the viewer's injected script restores, as the web viewer does.
struct ArtifactWebView: UIViewRepresentable {
    @Environment(\.openURL) private var openURL
    let url: URL
    /// A canvas zooms and pans its own board. On a Mac the trackpad pinch never
    /// reaches the page's scripts (the web view takes it as page zoom, which the
    /// board turns off), and two-finger scrolling may not either, so the app hands
    /// both over as `agentuse:native-zoom` and `agentuse:native-pan` events. The
    /// page ignores them while it gets the same input itself.
    var bridgesTrackpad = false
    /// The page pans and zooms itself (a canvas), so the web view's own scrolling
    /// and bounce would only fight its drags.
    var pageOwnsScrolling = false
    /// Changing this reloads the same revision after the reader's explicit refresh.
    var reloadID = 0
    var loading: Binding<Bool> = .constant(false)
    var loadError: Binding<String?> = .constant(nil)
    let onLoad: () -> Void
    var onTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(scope: url, reloadID: reloadID, loading: loading, loadError: loadError, openURL: openURL, onTap: onTap) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = false
        if pageOwnsScrolling {
            view.scrollView.isScrollEnabled = false
            view.scrollView.bounces = false
        }
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        if bridgesTrackpad {
            let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pinched(_:)))
            pinch.delegate = context.coordinator
            view.addGestureRecognizer(pinch)
            // Trackpad scrolling only: clicks and drags stay the page's.
            let scroll = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.scrolled(_:)))
            scroll.allowedScrollTypesMask = .continuous
            scroll.allowedTouchTypes = []
            scroll.delegate = context.coordinator
            view.addGestureRecognizer(scroll)
            context.coordinator.webView = view
        }
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.onLoad = onLoad
        context.coordinator.onTap = onTap
        context.coordinator.openURL = openURL
        context.coordinator.loading = loading
        context.coordinator.loadError = loadError
        let sameRevision = context.coordinator.scope == url
        guard !sameRevision || context.coordinator.reloadID != reloadID else { return }
        context.coordinator.scope = url
        context.coordinator.reloadID = reloadID
        context.coordinator.navigationID &+= 1
        let navigationID = context.coordinator.navigationID
        Task { @MainActor in
            let position = try? await view.evaluateJavaScript("[Math.round(scrollX), Math.round(scrollY)]") as? [Int]
            guard context.coordinator.navigationID == navigationID else { return }
            loading.wrappedValue = true
            if sameRevision, let displayed = view.url, context.coordinator.contains(displayed) {
                context.coordinator.pendingScroll = pageOwnsScrolling ? nil : position
                view.reloadFromOrigin()
                return
            }
            context.coordinator.pendingScroll = nil
            var next = URLComponents(url: url, resolvingAgainstBaseURL: false)
            if pageOwnsScrolling {
                // A canvas uses its fragment for the selected page, not scroll coordinates.
                next?.percentEncodedFragment = view.url?.fragment(percentEncoded: true)
            } else if let position, position.count == 2 {
                next?.fragment = "sy=\(position[1])&sx=\(position[0])"
            }
            var request = URLRequest(url: next?.url ?? url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            view.load(request)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, UIGestureRecognizerDelegate {
        var scope: URL
        var reloadID: Int
        var navigationID = 0
        var pendingScroll: [Int]?
        private var rejectedResponse = false
        var loading: Binding<Bool>
        var loadError: Binding<String?>
        var openURL: OpenURLAction
        var onLoad: (() -> Void)?
        var onTap: () -> Void

        init(scope: URL, reloadID: Int, loading: Binding<Bool>, loadError: Binding<String?>, openURL: OpenURLAction, onTap: @escaping () -> Void) {
            self.scope = scope
            self.reloadID = reloadID
            self.loading = loading
            self.loadError = loadError
            self.openURL = openURL
            self.onTap = onTap
        }

        @objc func tapped() { onTap() }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            rejectedResponse = false
            loading.wrappedValue = true
        }

        /// iOS kills the page's process when it outgrows its memory; load it again rather than leave a blank screen.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            loading.wrappedValue = true
            loadError.wrappedValue = nil
            webView.reload()
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            if response.isForMainFrame, let http = response.response as? HTTPURLResponse, !(200..<400).contains(http.statusCode) {
                rejectedResponse = true
                loadError.wrappedValue = "Couldn't load this artifact (HTTP \(http.statusCode))."
                pendingScroll = nil
                loading.wrappedValue = false
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let url = webView.url, contains(url) else { return }
            onLoad?()
            loadError.wrappedValue = nil
            if let position = pendingScroll, position.count == 2 {
                pendingScroll = nil
                webView.evaluateJavaScript("scrollTo(\(position[0]), \(position[1]))", completionHandler: nil)
            }
            loading.wrappedValue = false
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { show(error) }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { show(error) }

        private func show(_ error: Error) {
            // Cancelling a rejected HTTP response also produces "Frame load interrupted".
            guard !rejectedResponse else { return }
            let failure = error as NSError
            guard !(failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled) else { return }
            pendingScroll = nil
            loading.wrappedValue = false
            loadError.wrappedValue = error.localizedDescription
        }

        weak var webView: WKWebView?
        private var lastPinchScale: CGFloat = 1

        @objc func pinched(_ pinch: UIPinchGestureRecognizer) {
            guard let webView else { return }
            if pinch.state == .began { lastPinchScale = 1 }
            guard pinch.state == .changed, pinch.scale > 0 else { return }
            let factor = pinch.scale / lastPinchScale
            lastPinchScale = pinch.scale
            let at = pinch.location(in: webView)
            send("agentuse:native-zoom", ["factor": Double(factor), "x": Double(at.x), "y": Double(at.y)], to: webView)
        }

        private var lastScroll: CGPoint = .zero

        @objc func scrolled(_ pan: UIPanGestureRecognizer) {
            guard let webView else { return }
            if pan.state == .began { lastScroll = .zero }
            // Fingers lifted: the page glides on at this speed, as a scroll view would.
            if pan.state == .ended {
                let velocity = pan.velocity(in: webView)
                let at = pan.location(in: webView)
                send("agentuse:native-pan-end", ["vx": Double(velocity.x), "vy": Double(velocity.y), "x": Double(at.x), "y": Double(at.y)], to: webView)
                return
            }
            guard pan.state == .changed else { return }
            let total = pan.translation(in: webView)
            let delta = CGPoint(x: total.x - lastScroll.x, y: total.y - lastScroll.y)
            lastScroll = total
            let at = pan.location(in: webView)
            send("agentuse:native-pan", ["dx": Double(delta.x), "dy": Double(delta.y), "x": Double(at.x), "y": Double(at.y)], to: webView)
        }

        private func send(_ event: String, _ detail: [String: Double], to webView: WKWebView) {
            let fields = detail.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
            webView.evaluateJavaScript("window.dispatchEvent(new CustomEvent('\(event)', { detail: { \(fields) } }))", completionHandler: nil)
        }

        // The page keeps its own taps (links, buttons); this one only watches.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func contains(_ url: URL) -> Bool {
            let scopePath = scope.path()
            let bundlePath = scopePath.hasSuffix("/") ? scopePath : scopePath + "/"
            return AppLink.sameServer(url, scope) && (url.path() == scopePath || url.path().hasPrefix(bundlePath))
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if contains(url) { return .allow }
            if action.navigationType == .linkActivated {
                if sameDocument(url, action.sourceFrame.request.url ?? scope) { return .allow }
                if ["http", "https", "mailto", AppLink.scheme].contains(url.scheme?.lowercased() ?? "") {
                    openURL(url)
                }
                return .cancel
            }
            // A canvas's frames are the viewer's own sandboxed iframes; only the top page is held to its scope.
            if action.targetFrame?.isMainFrame == false, AppLink.sameServer(url, scope) { return .allow }
            return .cancel
        }
    }
}

private func sameDocument(_ link: URL, _ document: URL) -> Bool {
    guard AppLink.sameServer(link, document) else { return false }
    var linkParts = URLComponents(url: link, resolvingAgainstBaseURL: false)
    var documentParts = URLComponents(url: document, resolvingAgainstBaseURL: false)
    linkParts?.fragment = nil
    documentParts?.fragment = nil
    return linkParts == documentParts
}
