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

/// The stored file the viewer serves, which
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
    var fullBleed = false
    var fillsMacTitlebar = false
    var keyboard: ReaderWebKeyboard? = nil
    var ownsEscape = false
    var onEscape: (() -> Void)? = nil
    /// Changing this reloads the same revision after the reader's explicit refresh.
    var reloadID = 0
    var loading: Binding<Bool> = .constant(false)
    var loadError: Binding<String?> = .constant(nil)
    var onLoad: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(scope: url, reloadID: reloadID, loading: loading, loadError: loadError, openURL: openURL, keyboard: keyboard)
    }

    func makeUIView(context: Context) -> ReaderWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.preferences.isElementFullscreenEnabled = true
        if keyboard != nil && (Platform.isMac || onEscape != nil) {
            config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "readerFocus")
            config.userContentController.addUserScript(WKUserScript(
                source: ReaderWebKeyboard.focusScript, injectionTime: .atDocumentEnd,
                forMainFrameOnly: false, in: .defaultClient
            ))
        }
        if !Platform.isMac, onEscape != nil {
            config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "readerEscape")
            config.userContentController.addUserScript(WKUserScript(
                source: ReaderWebKeyboard.escapeScript, injectionTime: .atDocumentStart,
                forMainFrameOnly: false, in: .defaultClient
            ))
        }
        if pageOwnsScrolling {
            if keyboard != nil {
                config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "canvasControlFrames")
            }
            config.userContentController.addUserScript(WKUserScript(
                source: CanvasReaderBridge.script, injectionTime: .atDocumentEnd,
                forMainFrameOnly: true, in: .defaultClient
            ))
        }
        let view = ReaderWebView(frame: .zero, configuration: config)
        keyboard?.attach(to: view)
        view.reportsCanvasInsets = pageOwnsScrolling
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = false
        if pageOwnsScrolling {
            view.scrollView.isScrollEnabled = false
            view.scrollView.bounces = false
        }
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

    func updateUIView(_ view: ReaderWebView, context: Context) {
        view.fullBleed = fullBleed
        view.fillsMacTitlebar = fillsMacTitlebar
        if !Platform.isMac {
            view.onReaderEscape = onEscape
            view.readerOwnsEscape = ownsEscape
            context.coordinator.onEscape = ownsEscape ? onEscape : nil
        }
        context.coordinator.onLoad = onLoad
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

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, UIGestureRecognizerDelegate {
        var scope: URL
        var reloadID: Int
        var navigationID = 0
        var pendingScroll: [Int]?
        private var rejectedResponse = false
        var loading: Binding<Bool>
        var loadError: Binding<String?>
        var openURL: OpenURLAction
        var onEscape: (() -> Void)?
        var onLoad: (() -> Void)?
        private let keyboard: ReaderWebKeyboard?

        init(scope: URL, reloadID: Int, loading: Binding<Bool>, loadError: Binding<String?>, openURL: OpenURLAction, keyboard: ReaderWebKeyboard?) {
            self.scope = scope
            self.reloadID = reloadID
            self.loading = loading
            self.loadError = loadError
            self.openURL = openURL
            self.keyboard = keyboard
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let keyboard, let webView = message.webView, webView === keyboard.webView else { return }
            if message.name == "readerEscape" {
                onEscape?()
                return
            }
            if message.name == "canvasControlFrames", message.frameInfo.isMainFrame,
               let controls = message.body as? [String: Any],
               let width = controls["width"] as? Double, let height = controls["height"] as? Double,
               let rects = controls["rects"] as? [[Double]], let frameOpen = controls["frameOpen"] as? Bool,
               let usesNativeFrameExit = controls["usesNativeFrameExit"] as? Bool {
                keyboard.updateCanvasControls(rects, viewport: CGSize(width: width, height: height),
                                              frameOpen: frameOpen, usesNativeFrameExit: usesNativeFrameExit)
                return
            }
            guard message.name == "readerFocus", let focus = message.body as? [String: Any], let frame = focus["frame"] as? String,
                  let focused = focus["focused"] as? Bool, let editing = focus["editing"] as? Bool else { return }
            keyboard.updateFocus(frame: frame, focused: focused, editing: editing)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            if webView === keyboard?.webView { keyboard?.resetDocument() }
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
            (webView as? ReaderWebView)?.updateCanvasInsets(force: true)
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

        // The native trackpad bridge runs alongside WebKit's gesture recognizers.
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

/// WebKit otherwise reapplies the Duo side-column inset inside the expanded reader.
final class ReaderWebView: WKWebView {
    var fullBleed = false {
        didSet {
            guard fullBleed != oldValue else { return }
            scrollView.contentInsetAdjustmentBehavior = fullBleed ? .never : .automatic
            safeAreaInsetsDidChange()
            setNeedsLayout()
        }
    }

    override var safeAreaInsets: UIEdgeInsets { fullBleed ? .zero : super.safeAreaInsets }

    var onReaderEscape: (() -> Void)?
    var readerOwnsEscape = false

    override var keyCommands: [UIKeyCommand]? {
        guard onReaderEscape != nil else { return super.keyCommands }
        let escape = UIKeyCommand(
            input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapeReader)
        )
        escape.wantsPriorityOverSystemBehavior = true
        return [escape] + (super.keyCommands ?? [])
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(escapeReader) { return readerOwnsEscape && fullscreenState == .notInFullscreen }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc private func escapeReader() {
        if readerOwnsEscape { onReaderEscape?() }
    }

    var reportsCanvasInsets = false
    var fillsMacTitlebar = false {
        didSet {
            if oldValue != fillsMacTitlebar { updateCanvasInsets() }
        }
    }
    private var canvasInsets: UIEdgeInsets?

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updateCanvasInsets()
    }

    func updateCanvasInsets(force: Bool = false) {
        guard reportsCanvasInsets else { return }
        let insets = (fullBleed || fillsMacTitlebar) ? (window?.safeAreaInsets ?? .zero) : .zero
        guard force || insets != canvasInsets else { return }
        canvasInsets = insets
        let top = Int(ceil(insets.top))
        let left = Int(ceil(insets.left))
        let right = Int(ceil(insets.right))
        let bottom = Int(ceil(insets.bottom))
        let titlebar = fillsMacTitlebar ? top : 0
        let script = "globalThis.setCanvasReaderInsets?.(\(top), \(left), \(right), \(bottom), \(titlebar))"
        evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
    }
}

@MainActor
@Observable
final class ReaderWebKeyboard {
    private(set) weak var webView: WKWebView?
    private(set) var elementFullScreen = false
    @ObservationIgnored private var fullscreenObservation: NSKeyValueObservation?
    private(set) var isEditing = false
    private(set) var canvasControlFrames: [CGRect] = []
    private(set) var canvasFrameOpen = false
    private(set) var canvasUsesNativeFrameExit = false
    private(set) var hasWebFocus = false
    private var focusedFrame: String?

    fileprivate func attach(to view: WKWebView) {
        webView = view
        // WebKit presents a player over the reader. Let it own dismissal
        // through both transitions, even when a canvas frame is underneath.
        fullscreenObservation = view.observe(\.fullscreenState, options: [.initial, .new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                self?.elementFullScreen = view.fullscreenState != .notInFullscreen
            }
        }
        resetDocument()
    }

    fileprivate func resetDocument() {
        clearFocus()
        canvasControlFrames = []
        canvasFrameOpen = false
        canvasUsesNativeFrameExit = false
    }

    fileprivate func clearFocus() {
        focusedFrame = nil
        hasWebFocus = false
        isEditing = false
    }

    fileprivate func updateFocus(frame: String, focused: Bool, editing: Bool) {
        if focused {
            focusedFrame = frame
            hasWebFocus = true
            isEditing = editing
        } else if focusedFrame == frame {
            clearFocus()
        }
    }

    fileprivate func updateCanvasControls(_ rects: [[Double]], viewport: CGSize, frameOpen: Bool, usesNativeFrameExit: Bool) {
        if canvasFrameOpen != frameOpen { canvasFrameOpen = frameOpen }
        if canvasUsesNativeFrameExit != usesNativeFrameExit { canvasUsesNativeFrameExit = usesNativeFrameExit }
        guard viewport.width.isFinite, viewport.height.isFinite, viewport.width > 0,
              viewport.height > 0, let webView, webView.window != nil else { return }
        let scaleX = webView.bounds.width / viewport.width
        let scaleY = webView.bounds.height / viewport.height
        let frames = rects.compactMap { coordinates -> CGRect? in
            guard coordinates.count == 4, coordinates.allSatisfy(\.isFinite) else { return nil }
            let rect = CGRect(
                x: coordinates[0] * scaleX, y: coordinates[1] * scaleY,
                width: coordinates[2] * scaleX, height: coordinates[3] * scaleY
            )
            return rect.isEmpty ? nil : webView.convert(rect, to: nil).integral
        }
        if canvasControlFrames != frames { canvasControlFrames = frames }
    }

    func closeCanvasFrame() async -> Bool {
        guard let webView else { return false }
        // WebKit may see Escape and close the frame before the native shortcut's
        // JavaScript round trip. Keep that press at the frame layer.
        let hadOpenFrame = canvasFrameOpen
        let closed = try? await webView.evaluateJavaScript(
            "globalThis.closeCanvasReaderFrame?.() ?? false", in: nil, contentWorld: .defaultClient
        )
        return hadOpenFrame || closed as? Bool == true
    }

    func stepCanvasFrame(_ direction: Int) {
        let label = direction < 0 ? "Previous frame" : "Next frame"
        let script = "document.querySelector('.canvas-fullscreen-bar button[aria-label=\"\(label)\"]')?.click()"
        webView?.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
    }

    /// Observe first-responder changes in WebKit's isolated script world, including
    /// sandboxed frame documents. Native shortcuts stay out of an input's key events.
    fileprivate static let focusScript = """
        (() => {
          const frame = String(Math.random());
          const report = () => {
            const focused = document.hasFocus();
            let element = document.activeElement;
            while (element?.shadowRoot?.activeElement) element = element.shadowRoot.activeElement;
            if (focused && element?.matches("iframe, frame")) return;
            const editing = !!(element?.matches("input, textarea, select") || element?.isContentEditable);
            window.webkit.messageHandlers.readerFocus.postMessage({ frame, focused, editing });
          };
          const scheduleReport = () => setTimeout(report, 0);
          document.addEventListener("focusin", scheduleReport, true);
          document.addEventListener("focusout", scheduleReport, true);
          window.addEventListener("focus", scheduleReport);
          window.addEventListener("blur", scheduleReport);
          report();
        })();
        """
    // A canvas iframe can own the key event before the main document sees it.
    // Forward real presses from all frames to the same native dismissal.
    fileprivate static let escapeScript = """
        window.addEventListener("keydown", (event) => {
          if (!document.fullscreenElement && event.isTrusted && event.key === "Escape" &&
              !event.altKey && !event.ctrlKey && !event.metaKey && !event.shiftKey) {
            if (window.top === window && document.querySelector(".canvas-fullscreen")) {
              event.preventDefault();
              event.stopImmediatePropagation();
            }
            window.webkit.messageHandlers.readerEscape.postMessage(null);
          }
        }, true);
        """
}

private enum CanvasReaderBridge {
    // This runs only in the viewer's canvas document. Keep it compatible with
    // viewers that still call the frame button "Exit full screen".
    static let script = """
        (() => {
          let inset = 0;
          let observed = [];
          let pending = false;
          const bridge = window.webkit.messageHandlers.canvasControlFrames;
          if (bridge) document.documentElement.setAttribute("data-native-frame-exit", "");
          const frameExit = (frame) => frame?.querySelector(
            '.canvas-frame-exit, .canvas-fullscreen-bar button[aria-label="Exit frame full screen"], .canvas-fullscreen-bar button[aria-label="Exit full screen"]'
          );
          globalThis.closeCanvasReaderFrame = () => {
            const exit = frameExit(document.querySelector(".canvas-fullscreen"));
            if (!exit) return false;
            exit.click();
            return true;
          };
          const update = () => {
            const frame = document.querySelector(".canvas-fullscreen");
            const exit = frameExit(frame);
            const usesNativeFrameExit = exit?.matches(".canvas-frame-exit") === true;
            if (exit && exit.getAttribute("aria-label") !== "Exit frame full screen") {
              exit.setAttribute("aria-label", "Exit frame full screen");
            }
            const panel = document.querySelector(".canvas-panel");
            if (panel) {
              panel.style.top = inset ? (12 + inset) + "px" : "";
              panel.style.maxHeight = inset ? "calc(100% - " + (88 + inset) + "px)" : "";
            }
            const bar = frame?.querySelector(".canvas-fullscreen-bar");
            if (bar && !usesNativeFrameExit) bar.style.paddingTop = inset ? inset + "px" : "";
            const controls = (frame ? [bar] : [panel, document.querySelector(".canvas-toolbar")]).filter(Boolean);
            if (controls.length !== observed.length || controls.some((control, index) => control !== observed[index])) {
              resize.disconnect();
              controls.forEach(control => resize.observe(control));
              observed = controls;
            }
            const rects = controls.map(control => {
              const rect = control.getBoundingClientRect();
              return [rect.x, rect.y, rect.width, rect.height];
            });
            bridge?.postMessage({
              width: innerWidth, height: innerHeight, rects, frameOpen: !!frame, usesNativeFrameExit
            });
          };
          const schedule = () => {
            if (pending) return;
            pending = true;
            requestAnimationFrame(() => { pending = false; update(); });
          };
          const resize = new ResizeObserver(schedule);
          globalThis.setCanvasReaderInsets = (top, left, right, bottom, titlebar) => {
            inset = titlebar;
            document.documentElement.style.setProperty("--canvas-reader-safe-top", top + "px");
            document.documentElement.style.setProperty("--canvas-reader-safe-left", left + "px");
            document.documentElement.style.setProperty("--canvas-reader-safe-right", right + "px");
            document.documentElement.style.setProperty("--canvas-reader-safe-bottom", bottom + "px");
            schedule();
          };
          window.addEventListener("resize", schedule);
          new MutationObserver(schedule).observe(document.body, { childList: true, subtree: true });
          update();
        })();
        """
}

private func sameDocument(_ link: URL, _ document: URL) -> Bool {
    guard AppLink.sameServer(link, document) else { return false }
    var linkParts = URLComponents(url: link, resolvingAgainstBaseURL: false)
    var documentParts = URLComponents(url: document, resolvingAgainstBaseURL: false)
    linkParts?.fragment = nil
    documentParts?.fragment = nil
    return linkParts == documentParts
}
