import SwiftUI
import WebKit

/// A handback's card visual: the sanitized page from /api/handbacks/:id/card,
/// with scripts off, no stored data, and its own height so the handback
/// scrolls as one page. Links open in Safari, never inside the card.
struct CardWebView: UIViewRepresentable {
    let url: URL
    @Binding var height: CGFloat
    /// Set once the page has loaded (or failed), so the panel can show a spinner until then.
    @Binding var loaded: Bool

    func makeCoordinator() -> Coordinator { Coordinator(height: $height, loaded: $loaded) }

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
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        if view.url != url, !view.isLoading { view.load(URLRequest(url: url)) }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private var height: Binding<CGFloat>
        private var loaded: Binding<Bool>
        private var observation: NSKeyValueObservation?

        init(height: Binding<CGFloat>, loaded: Binding<Bool>) {
            self.height = height
            self.loaded = loaded
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded.wrappedValue = true }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loaded.wrappedValue = true }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loaded.wrappedValue = true }

        func observe(_ view: WKWebView) {
            // With scripts off the page can't report its height; the scroll
            // view's content size is the page's laid-out size.
            observation = view.scrollView.observe(\.contentSize, options: [.new]) { [weak self] scroll, _ in
                let next = ceil(scroll.contentSize.height)
                DispatchQueue.main.async {
                    guard let self, next > 0, abs(self.height.wrappedValue - next) > 0.5 else { return }
                    self.height.wrappedValue = next
                }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.navigationType == .linkActivated, let url = action.request.url {
                await UIApplication.shared.open(url)
                return .cancel
            }
            return .allow
        }
    }
}

/// An artifact opened full screen: the stored file the viewer serves, which
/// for HTML is already sanitized and carries its CSP. Navigation stays inside
/// this artifact's stored files; any other link opens in Safari. A new url is
/// the next revision: it loads with the page's scroll position in `#sy=&sx=`,
/// which the viewer's injected script restores, as the web viewer does.
struct ArtifactWebView: UIViewRepresentable {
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
    var onTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(scope: url, onTap: onTap) }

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
        context.coordinator.onTap = onTap
        guard context.coordinator.scope != url else { return }
        context.coordinator.scope = url
        Task { @MainActor in
            let position = try? await view.evaluateJavaScript("[Math.round(scrollX), Math.round(scrollY)]") as? [Int]
            var next = URLComponents(url: url, resolvingAgainstBaseURL: false)
            if let position, position.count == 2 { next?.fragment = "sy=\(position[1])&sx=\(position[0])" }
            view.load(URLRequest(url: next?.url ?? url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, UIGestureRecognizerDelegate {
        var scope: URL
        var onTap: () -> Void

        init(scope: URL, onTap: @escaping () -> Void) {
            self.scope = scope
            self.onTap = onTap
        }

        @objc func tapped() { onTap() }

        /// iOS kills the page's process when it outgrows its memory; load it again rather than leave a blank screen.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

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

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if url.host() == scope.host(), url.path().hasPrefix(scope.path()) { return .allow }
            // A canvas's frames are the viewer's own sandboxed iframes; only the top page is held to its scope.
            if action.targetFrame?.isMainFrame == false, url.host() == scope.host() { return .allow }
            if action.navigationType == .linkActivated, ["http", "https", "mailto"].contains(url.scheme ?? "") {
                await UIApplication.shared.open(url)
            }
            return .cancel
        }
    }
}
