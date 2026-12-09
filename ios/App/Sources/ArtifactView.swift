import SwiftUI

/// The reader polls the requested revision or permalink. Full screen changes
/// the surrounding controls while the same document or web view stays mounted.
/// HTML, images, PDFs and media load the stored file the viewer serves;
/// markdown and text are fetched and shown natively. The client is passed in
/// rather than read from the environment: on the Mac, reading the app model
/// here crashed on open ("No Observable object of type AppModel found").
struct ArtifactView: View {
    let client: APIClient
    let apiPath: String
    let back: () -> Void
    @State private var current: FeedEntry
    @State private var isFullScreen = false
    @State private var text: String?
    @State private var document: MarkdownDocument?
    @State private var error: String?
    @State private var contentFrame: CGRect = .zero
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
        self.client = client
        self.apiPath = apiPath
        self.back = back
        self.onPinChange = onPinChange
    }

    private var isText: Bool { ["markdown", "text", "agentuse"].contains(current.type) }
    private var subtitle: String { "\(current.projectName) · rev \(current.rev) · \(current.submittedAt.shortAge)" }

    var body: some View {
        Group {
            if Platform.isMac {
                VStack(spacing: 0) {
                    if !isFullScreen { macHeader }
                    content
                }
                // Only the header shares the title bar with the window buttons.
                .ignoresSafeArea(.container, edges: isFullScreen ? [] : .top)
            } else {
                phoneLayout
            }
        }
        .overlay {
            if isFullScreen {
                ReaderFullScreenExit(aboveCanvasToolbar: current.type == "canvas", action: { isFullScreen = false }) { actions }
            }
        }
        .task { await pollEntry() }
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

    /// Freezes what's on screen so the pen never scrolls the page under it.
    private func annotate() {
        guard let image = ScreenCapture.image(of: contentFrame) else { return }
        sketchBase = SketchBase(image: image)
    }

    private var phoneLayout: some View {
        NavigationStack {
            content
                .ignoresSafeArea(.container, edges: isFullScreen ? .all : [])
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: back) { Image(systemName: "chevron.backward") }
                            .accessibilityLabel("Back")
                    }
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text(current.title).font(.ui(.subheadline).weight(.semibold)).foregroundStyle(Studio.ink).lineLimit(1)
                            Text(subtitle).font(.ui(.caption)).foregroundStyle(Studio.mute)
                        }
                    }
                    if #available(iOS 27.1, *) {
                        fullScreenToolbarItem.axisBehavior(.verticalPreferred)
                    } else {
                        fullScreenToolbarItem
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("Artifact actions", systemImage: "ellipsis") { actions }
                    }
                }
                .toolbar(isFullScreen ? .hidden : .visible, for: .navigationBar)
        }
        .statusBarHidden(isFullScreen)
        .persistentSystemOverlays(isFullScreen ? .hidden : .automatic)
    }

    private var fullScreenToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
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
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Back")
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(current.title).font(.ui(.callout).weight(.semibold)).foregroundStyle(Studio.ink).lineLimit(1)
                Text(subtitle).font(.ui(.footnote)).foregroundStyle(Studio.mute).lineLimit(1)
            }
            Spacer(minLength: 12)
            fullScreenButton
                .buttonStyle(.plain)
                // Control-Command-F belongs to the Mac window.
                .keyboardShortcut(.return, modifiers: .command)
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
        ShareLink(item: viewerURL) { actionLabel("Share the viewer link", "square.and.arrow.up") }
    }

    private func actionLabel(_ title: String, _ symbol: String) -> some View {
        Label { Text(title) } icon: { headerIcon(symbol) }
    }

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

    @ViewBuilder private var content: some View {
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
        } else if isText {
            ScrollView {
                Group {
                    if let error {
                        Text(error).foregroundStyle(Studio.slate)
                    } else if let document {
                        MarkdownView(document: document)
                    } else if let text {
                        Text(text)
                            .textSelection(.enabled)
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
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { contentFrame = $0 }
            .task(id: current.id) { await loadText() }
        } else {
            ArtifactWebView(
                url: current.type == "canvas" ? client.canvasURL(current) : client.storeURL(current),
                bridgesTrackpad: current.type == "canvas" && Platform.isMac,
                pageOwnsScrolling: current.type == "canvas",
                fullBleed: isFullScreen && !Platform.isMac,
                loadError: $error
            )
                .overlay {
                    if let error {
                        Text(error)
                            .font(.ui(.body)).foregroundStyle(Studio.slate)
                            .padding()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Studio.ground)
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { contentFrame = $0 }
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

    /// Keeps what's on screen while the next revision loads, so it swaps without a flash.
    private func loadText() async {
        do {
            let source = try await client.text(of: current)
            error = nil
            if current.type == "markdown" {
                let base = client.storeURL(current).appending(path: current.entry)
                document = await Task.detached { MarkdownDocument(source: source, base: base) }.value
            } else {
                text = source
            }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The viewer answers 304 while nothing changed, so this costs one request per poll.
    private func pollEntry() async {
        var etag: String?
        while !Task.isCancelled {
            if let fresh = try? await client.entry(at: apiPath, etag: etag) {
                etag = fresh.etag
                if fresh.entry.id != current.id { current = fresh.entry }
                // A poll that left before a pin was sent would put the old state back.
                if !pinning { pinned = fresh.pinned }
            }
            try? await Task.sleep(for: Self.pollSeconds)
        }
    }
}
