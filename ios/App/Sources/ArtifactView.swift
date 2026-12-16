import AVFoundation
import SwiftUI

extension View {
    @ViewBuilder func expandsIntoReaderRail(_ enabled: Bool) -> some View {
        if #available(iOS 27.1, *) {
            modifier(ReaderRailInsets(expanded: enabled))
        } else {
            self
        }
    }
}

@available(iOS 27.1, *)
private struct ReaderRailInsets: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var rail
    let expanded: Bool

    func body(content: Content) -> some View {
        let edge: Edge.Set = rail == .leading ? .leading : .trailing
        content.ignoresSafeArea(.container, edges: expanded && rail != nil ? edge : [])
    }
}

@available(iOS 27.1, *)
private struct ReaderRailContext<Content: View>: View {
    @Environment(\.toolbarVerticalEdge) private var rail
    @ViewBuilder let content: (Bool) -> Content

    var body: some View { content(rail != nil) }
}

private struct CompactReaderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(Studio.ink)
            .opacity(configuration.isPressed ? 0.65 : 1)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

private struct ReaderToolbarCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(in: .capsule)
        } else {
            content.background(.thinMaterial, in: Capsule())
        }
    }
}

/// The reader polls the requested revision or permalink. Full screen changes
/// the surrounding controls while the same document or web view stays mounted.
/// Video files share the native player used by Markdown and Inbox clips.
/// WebKit remains the fallback for formats AVKit cannot load. The client is passed in
/// rather than read from the environment: on the Mac, reading the app model
/// here crashed on open ("No Observable object of type AppModel found").
struct ArtifactView: View {
    let client: APIClient
    let back: () -> Void
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .subheadline) private var minimumInlineTitleWidth: CGFloat = 80
    @State private var current: FeedEntry
    @State private var isFullScreen = false
    @State private var webKeyboard = ReaderWebKeyboard()
    @State private var nativeVideoFullScreen = false
    @State private var handlingCanvasEscape = false
    @State private var webEntry: FeedEntry?
    @State private var webVideoID: String?
    @State private var preparedVideo: AVPlayer?
    private let apiPath: String
    @State private var mediaReloadID = 0
    @State private var entryETag: String?
    @State private var entryRequest: UUID?
    @State private var webLoading = false
    @State private var text: String?
    @State private var document: MarkdownDocument?
    @State private var error: String?
    @State private var snapshot = ReaderSnapshot()
    @State private var sketchBase: SketchBase?
    @State private var notice: String?
    /// Unknown until the first poll answers, so the button never shows a guess.
    @State private var pinned: Bool?
    @State private var pinning = false
    @State private var pinError: String?
    private let onPinChange: () -> Void

    private static let pollSeconds: Duration = .seconds(5)

    init(entry: FeedEntry, client: APIClient, apiPath: String, back: @escaping () -> Void, onPinChange: @escaping () -> Void) {
        _current = State(initialValue: entry)
        _webEntry = State(initialValue: entry.usesWebView ? entry : nil)
        self.apiPath = apiPath
        self.client = client
        self.back = back
        self.onPinChange = onPinChange
    }

    private var editingMacPage: Bool { Platform.isMac && !current.isText && webKeyboard.isEditing }
    private var subtitle: String { "\(current.projectName) · rev \(current.rev) · \(current.submittedAt.shortAge)" }
    private var canvasFrameFullScreen: Bool {
        current.type == "canvas" && current.purgedAt == nil && webKeyboard.canvasUsesNativeFrameExit
    }
    private var readerExpanded: Bool { isFullScreen || canvasFrameFullScreen }
    private var webOwnsEscape: Bool {
        !Platform.isMac && current.type == "canvas" && current.purgedAt == nil &&
            (isFullScreen || webKeyboard.canvasFrameOpen)
    }
    private var playerFullScreen: Bool { nativeVideoFullScreen || webKeyboard.elementFullScreen }

    private var readerOwnsEscape: Bool {
        if playerFullScreen { return false }
        if Platform.isMac { return !editingMacPage }
        return readerExpanded && (!webOwnsEscape || !webKeyboard.hasWebFocus)
    }

    var body: some View {
        Group {
            if Platform.isMac {
                VStack(spacing: 0) {
                    if !readerExpanded { macHeader }
                    content
                }
                // Canvas content fills the titlebar area. Its interactive top
                // controls stay below the window buttons.
                .ignoresSafeArea(.container, edges: .top)
            } else {
                phoneLayout
            }
        }
        .overlay {
            if readerExpanded && !playerFullScreen {
                ReaderFullScreenExit(
                    reservedFrames: current.type == "canvas" ? webKeyboard.canvasControlFrames : [],
                    exitsCanvasFrame: canvasFrameFullScreen,
                    action: exitFullScreen,
                    onEscape: handleEscape,
                    onFrameStep: { webKeyboard.stepCanvasFrame($0) }
                )
                .padding(.bottom, current.type == "video" ? 52 : 0)
                .id(canvasFrameFullScreen)
            }
        }
        .background {
            if readerOwnsEscape {
                Button {
                    if !editingMacPage { handleEscape() }
                } label: { EmptyView() }
                    .keyboardShortcut(.cancelAction)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
        .onPreferenceChange(VideoFullScreenKey.self) { nativeVideoFullScreen = $0 }
        // Catalyst can also treat Escape as dismissal of the reader's cover.
        .interactiveDismissDisabled(editingMacPage || canvasFrameFullScreen || playerFullScreen)
        .task { await pollEntry() }
        .reloadCommand { await refreshEntry(force: true) }
        .fullScreenCover(item: $sketchBase) { base in
            SketchEditor(base: base.image, action: "Send") { sketch in
                try await client.comment(on: current, body: sketch.note, sketch: sketch.base64)
                notice = "Sent to the agent"
            }
        }
        .alert("The pin didn't change", isPresented: Binding(
            get: { pinError != nil },
            set: { if !$0 { pinError = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(pinError ?? "")
        }
        .overlay(alignment: .bottom) {
            if let notice {
                Text(notice)
                    .font(.ui(.subheadline).weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .foregroundStyle(Studio.onFill)
                    .background(Studio.fill, in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.opacity)
                    .task {
                        try? await Task.sleep(for: .seconds(2.5))
                        self.notice = nil
                    }
            }
        }
    }

    private func exitFullScreen() {
        if canvasFrameFullScreen {
            handleEscape()
        } else {
            isFullScreen = false
        }
    }

    private func handleEscape() {
        guard !playerFullScreen else { return }
        guard current.type == "canvas" else {
            leaveReaderLayer()
            return
        }
        guard !handlingCanvasEscape else { return }
        handlingCanvasEscape = true
        Task {
            let closedFrame = await webKeyboard.closeCanvasFrame()
            handlingCanvasEscape = false
            if !closedFrame { leaveReaderLayer() }
        }
    }

    private func leaveReaderLayer() {
        if isFullScreen {
            isFullScreen = false
        } else if Platform.isMac {
            back()
        }
    }

    /// Freezes what's on screen so the pen never scrolls the page under it.
    private func annotate() {
        Task { @MainActor in
            guard let image = await snapshot.image() else { return }
            sketchBase = SketchBase(image: image)
        }
    }

    private var phoneLayout: some View {
        NavigationStack {
            GeometryReader { geometry in
                if #available(iOS 27.1, *) {
                    ReaderRailContext { hasRail in
                        phoneReader(width: geometry.size.width, hasRail: hasRail)
                    }
                } else {
                    phoneReader(width: geometry.size.width, hasRail: false)
                }
            }
        }
        .statusBarHidden(readerExpanded)
        .persistentSystemOverlays(readerExpanded ? .hidden : .automatic)
    }

    private func phoneReader(width: CGFloat, hasRail: Bool) -> some View {
        let compactPortrait = horizontalSizeClass == .compact && verticalSizeClass != .compact
        let toolbarWidth = width - 32
        let hasRoomForTitle = toolbarWidth >= 6 * 44 + 2 * 6 + minimumInlineTitleWidth
        let inlineTitle = compactPortrait && !hasRail && hasRoomForTitle
        return content
            .expandsIntoReaderRail(readerExpanded)
            .ignoresSafeArea(.container, edges: canvasFrameFullScreen ? .all : [])
            .safeAreaInset(edge: .top, spacing: 0) {
                if compactPortrait && !inlineTitle && !readerExpanded {
                    readerTitle
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(Studio.ground)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if inlineTitle {
                    ToolbarItem(placement: .principal) {
                        compactReaderToolbar(width: toolbarWidth)
                    }
                } else {
                    ToolbarItem(placement: .topBarLeading) {
                        readerBackButton
                    }
                    if !compactPortrait {
                        ToolbarItem(placement: .principal) { readerTitle }
                    }
                    if #available(iOS 27.1, *) {
                        fullScreenToolbarItem.axisBehavior(.verticalPreferred)
                    } else {
                        fullScreenToolbarItem
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) { actions.labelStyle(.iconOnly) }
                }
            }
            .toolbar(readerExpanded ? .hidden : .visible, for: .navigationBar)
    }

    private func compactReaderToolbar(width: CGFloat) -> some View {
        // One principal item lets the title use the space between both groups.
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                readerBackButton
                fullScreenButton
            }
            .modifier(ReaderToolbarCapsule())
            readerTitle.frame(maxWidth: .infinity)
            HStack(spacing: 0) { actions }
                .modifier(ReaderToolbarCapsule())
        }
        .buttonStyle(CompactReaderButtonStyle())
        .frame(width: width)
    }

    private var readerBackButton: some View {
        Button(action: back) { Image(systemName: "chevron.backward") }
            .accessibilityLabel("Back")
    }

    private var readerTitle: some View {
        VStack(spacing: 0) {
            Text(current.title).font(.ui(.subheadline).weight(.semibold)).foregroundStyle(Studio.ink).lineLimit(1)
                .accessibilityIdentifier("artifact-reader-title")
            Text(subtitle).font(.ui(.caption)).foregroundStyle(Studio.mute).lineLimit(1)
        }
    }

    private var fullScreenToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            // A system bar item compresses below 44pt in compact layouts.
            HStack(spacing: 0) { fullScreenButton.buttonStyle(.plain) }
                .fixedSize()
        }
    }

    /// Like MacHeader: on the line of the window buttons and clear of them.
    private var macHeader: some View {
        HStack(spacing: 10) {
            Button(action: back) { headerIcon("chevron.backward") }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(current.title).font(.ui(.callout).weight(.semibold)).foregroundStyle(Studio.ink).lineLimit(1)
                Text(subtitle).font(.ui(.footnote)).foregroundStyle(Studio.mute).lineLimit(1)
            }
            Spacer(minLength: 12)
            fullScreenButton
                .buttonStyle(.plain)
                .background {
                    // A registered shortcut consumes Command-Return even if its
                    // action returns early. Let the page receive it while editing.
                    if !editingMacPage {
                        Button {
                            guard !editingMacPage else { return }
                            isFullScreen = true
                        } label: { EmptyView() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                    }
                }
            actions
                .buttonStyle(.plain)
                .labelStyle(.iconOnly)
                .foregroundStyle(Studio.ink)
        }
        .frame(minHeight: 44)
        .padding(.leading, 80)
        .padding(.trailing, 14)
        .padding(.top, 2)
        .padding(.bottom, 6)
        .background(Studio.ground)
        .overlay(alignment: .bottom) { Studio.line.frame(height: 1) }
    }

    private var fullScreenButton: some View {
        Button { isFullScreen = true } label: {
            Label {
                Text("Full screen")
            } icon: {
                headerIcon("arrow.up.left.and.arrow.down.right")
            }
            .labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .help("Full screen")
        .accessibilityLabel("Full screen")
        .accessibilityIdentifier("artifact-reader-enter")
    }

    @ViewBuilder private var actions: some View {
        if let pinned {
            Button { Task { await setPinned(!pinned) } } label: {
                actionLabel(pinned ? "Unpin" : "Pin to top of feed", pinned ? "pin.fill" : "pin")
            }
            .disabled(pinning)
            .help(pinned ? "Unpin" : "Pin to top of feed")
        }
        Button { annotate() } label: { actionLabel("Draw on it for the agent", "pencil.tip.crop.circle") }
        Link(destination: viewerURL) { actionLabel("Open in the viewer", "safari") }
            .environment(\.openURL, OpenURLAction { _ in .systemAction })
        if isImage {
            ImageShareButton(url: client.storeURL(current), name: current.title)
        } else {
            ShareLink(item: viewerURL) { actionLabel("Share the viewer link", "square.and.arrow.up") }
        }
    }

    private func actionLabel(_ title: String, _ symbol: String) -> some View {
        Label { Text(title) } icon: { headerIcon(symbol) }
    }

    private var isImage: Bool { ["png", "jpg", "webp"].contains(current.type) }

    private var viewerURL: URL {
        apiPath == client.latestPath(current) ? client.permalink(current) : client.url("/a/\(AppLink.pathSegment(current.id))")
    }

    @ViewBuilder private func headerIcon(_ name: String) -> some View {
        if Platform.isMac {
            // A fixed glyph box, not a font size: text-style glyphs sit on a
            // baseline, so the taller share arrow rode lower than the compass.
            Image(systemName: name)
                .resizable()
                .scaledToFit()
                .fontWeight(.semibold)
                .frame(width: 16, height: 16)
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        } else {
            Image(systemName: name)
        }
    }

    private var content: some View {
        ReaderSurface(snapshot: snapshot, content: artifactBody)
    }

    private var artifactBody: some View {
        ZStack {
            if let entry = webEntry {
                ArtifactWebView(
                    url: entry.type == "canvas" ? client.canvasURL(entry) : client.storeURL(entry),
                    bridgesTrackpad: entry.type == "canvas" && Platform.isMac,
                    pageOwnsScrolling: entry.type == "canvas",
                    fullBleed: readerExpanded && !Platform.isMac,
                    fillsMacTitlebar: readerExpanded && Platform.isMac,
                    keyboard: webKeyboard,
                    ownsEscape: webOwnsEscape,
                    onEscape: entry.type == "canvas" ? handleEscape : nil,
                    reloadID: mediaReloadID, loading: $webLoading, loadError: $error,
                    onLoad: { if webEntry?.id == entry.id { current = entry } }
                )
            }
            nativeContent
        }
        .overlay(alignment: .top) {
            if webLoading && webEntry != nil {
                ProgressView()
                    .padding(12)
                    .background(Studio.raised, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.top, 8)
            } else if let error, !current.isText || document != nil || text != nil {
                Text(error)
                    .font(.ui(.subheadline))
                    .foregroundStyle(Studio.ink)
                    .padding(12)
                    .background(Studio.surface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Studio.control))
                    .padding(.top, 8)
                    .padding(.horizontal, 16)
                    .accessibilityAddTraits(.isStaticText)
            }
        }
    }

    @ViewBuilder private var nativeContent: some View {
        if let purgedAt = current.purgedAt {
            VStack(spacing: 8) {
                Text("Deleted to free space").font(.serif(.title2)).foregroundStyle(Studio.ink)
                Text("\(current.title) was deleted \(purgedAt.formatted(date: .abbreviated, time: .omitted)). Submit it again to bring it back.")
                    .font(.ui(.subheadline))
                    .foregroundStyle(Studio.slate)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 420)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if current.type == "video", webEntry?.id != current.id {
            InlineVideo(url: client.storeURL(current), layout: .reader, label: current.title, preparedPlayer: preparedVideo) {
                guard webEntry == nil else { return }
                preparedVideo = nil
                webVideoID = current.id
                webEntry = current
            }
            .id("\(current.id):\(mediaReloadID)")
        } else if current.isText {
            ScrollView {
                Group {
                    if let document {
                        MarkdownView(document: document)
                            .textSelection(.enabled)
                    } else if let text {
                        Text(text)
                            .textSelection(.enabled)
                    } else if let error {
                        Text(error).foregroundStyle(Studio.slate)
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.vertical, 26)
                .frame(maxWidth: 764)
                .background(Studio.raised, in: RoundedRectangle(cornerRadius: 22))
                .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Studio.line))
                .padding(12)
                .frame(maxWidth: .infinity)
            }
            .background(Studio.ground)
        }
    }

    private func setPinned(_ pin: Bool) async {
        pinning = true
        defer { pinning = false }
        do {
            try await client.setPinned(current, pin)
            pinned = pin
            notice = pin ? "Pinned to the top of the feed" : "Unpinned"
            onPinChange()
        } catch {
            pinError = error.localizedDescription
        }
    }

    private func pollEntry() async {
        while !Task.isCancelled {
            await refreshEntry(force: false)
            try? await Task.sleep(for: Self.pollSeconds)
        }
    }

    /// A manual reload supersedes a pending poll, including a poll of a linked older revision.
    private func refreshEntry(force: Bool) async {
        guard force || entryRequest == nil else { return }
        let request = UUID()
        entryRequest = request
        defer { if entryRequest == request { entryRequest = nil } }

        do {
            guard let fresh = try await client.entry(at: apiPath, etag: force ? nil : entryETag),
                  entryRequest == request, !Task.isCancelled else { return }
            let entry = fresh.entry
            if entry.isText, entry.purgedAt == nil,
               force || current.id != entry.id || (text == nil && document == nil) {
                let source = try await client.text(of: entry, reload: force)
                let base = client.storeURL(entry).appending(path: entry.entry)
                let parsed = entry.type == "markdown"
                    ? await Task.detached { MarkdownDocument(source: source, base: base) }.value : nil
                guard entryRequest == request, !Task.isCancelled else { return }
                document = parsed
                text = parsed == nil ? source : nil
            }
            // Keep the playing revision on screen while AVKit buffers the next one.
            if entry.type == "video", entry.purgedAt == nil, current.id != entry.id, webVideoID != entry.id {
                let item = AVPlayerItem(url: client.storeURL(entry))
                let player = AVPlayer(playerItem: item)
                for await status in item.publisher(for: \.status).values where status != .unknown {
                    guard entryRequest == request, !Task.isCancelled else { return }
                    if status == .failed { webVideoID = entry.id }
                    else { preparedVideo = player }
                    break
                }
                guard entryRequest == request, !Task.isCancelled else { return }
            } else if force || entry.type != "video" || entry.purgedAt != nil {
                preparedVideo = nil
            }
            if force { mediaReloadID += 1 }
            let usesWebView = entry.usesWebView || (entry.id == webVideoID && entry.purgedAt == nil)
            if usesWebView {
                // Keep the displayed revision until its replacement finishes navigating.
                webEntry = entry
                if current.id == entry.id { current = entry }
            } else {
                webEntry = nil
                current = entry
                webLoading = false
            }
            if force || !usesWebView { error = nil }
            entryETag = fresh.etag
            if !pinning { pinned = fresh.pinned }
        } catch {
            // Polls stay quiet once content is visible. Explicit reloads report errors in place.
            guard entryRequest == request, !Task.isCancelled else { return }
            if force || (current.isText && text == nil && document == nil) {
                // This reader already has a server entry for the same route.
                if case APIClient.Failure.entryNotFound = error {
                    self.error = "This artifact or revision was deleted."
                } else {
                    self.error = error.localizedDescription
                }
            }
        }
    }
}

private extension FeedEntry {
    var isText: Bool { ["markdown", "text", "agentuse"].contains(type) }
    var usesWebView: Bool { !isText && type != "video" && purgedAt == nil }
}
