import SwiftUI

/// An artifact opened full screen: it polls the requested revision or permalink
/// like the web detail page and swaps in a resubmitted version, keeping
/// the scroll position of an HTML page. On the iPhone a tap on the page hides
/// or shows the bars; the Mac draws its own header on the window buttons' line.
/// HTML, images, PDFs and media load the stored file the viewer serves;
/// markdown and text are fetched and shown natively. The client is passed in
/// rather than read from the environment: on the Mac, reading the app model
/// here crashed on open ("No Observable object of type AppModel found").
struct ArtifactView: View {
    let client: APIClient
    let back: () -> Void
    @State private var current: FeedEntry
    @State private var webEntry: FeedEntry?
    private let apiPath: String
    @State private var webReloadID = 0
    @State private var entryETag: String?
    @State private var entryRequest: UUID?
    @State private var webLoading = false
    @State private var barsHidden = false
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
        _webEntry = State(initialValue: entry.usesWebView ? entry : nil)
        self.apiPath = apiPath
        self.client = client
        self.back = back
        self.onPinChange = onPinChange
    }

    private var subtitle: String { "\(current.projectName) · rev \(current.rev) · \(current.submittedAt.shortAge)" }

    var body: some View {
        Group {
            if Platform.isMac {
                VStack(spacing: 0) {
                    macHeader
                    content
                }
                .ignoresSafeArea(.container, edges: .top)
            } else {
                phoneLayout
            }
        }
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

    /// Freezes what's on screen so the pen never scrolls the page under it.
    private func annotate() {
        guard let image = ScreenCapture.image(of: contentFrame) else { return }
        sketchBase = SketchBase(image: image)
    }

    private var phoneLayout: some View {
        NavigationStack {
            content
                .ignoresSafeArea(edges: barsHidden ? .all : [])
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
                    ToolbarItemGroup(placement: .topBarTrailing) { actions }
                }
                .toolbar(barsHidden ? .hidden : .visible, for: .navigationBar)
                .statusBarHidden(barsHidden)
                .animation(.easeInOut(duration: 0.2), value: barsHidden)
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
            actions
                .buttonStyle(.plain)
                .foregroundStyle(Studio.ink)
        }
        .frame(height: 28)
        .padding(.leading, 80)
        .padding(.trailing, 14)
        .padding(.top, 2)
        .padding(.bottom, 6)
        .background(Studio.ground)
        .overlay(alignment: .bottom) { Studio.line.frame(height: 1) }
    }

    @ViewBuilder private var actions: some View {
        if let pinned {
            Button { Task { await setPinned(!pinned) } } label: { headerIcon(pinned ? "pin.fill" : "pin") }
                .disabled(pinning)
                .accessibilityLabel(pinned ? "Unpin" : "Pin to top of feed")
                .help(pinned ? "Unpin" : "Pin to top of feed")
        }
        Button { annotate() } label: { headerIcon("pencil.tip.crop.circle") }
            .accessibilityLabel("Draw on it for the agent")
        Link(destination: viewerURL) { headerIcon("safari") }
            .environment(\.openURL, OpenURLAction { _ in .systemAction })
            .accessibilityLabel("Open in the viewer")
        ShareLink(item: viewerURL) { headerIcon("square.and.arrow.up") }
            .accessibilityLabel("Share the viewer link")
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

    private var content: some View {
        ZStack {
            if let entry = webEntry {
                ArtifactWebView(
                    url: entry.type == "canvas" ? client.canvasURL(entry) : client.storeURL(entry),
                    bridgesTrackpad: entry.type == "canvas" && Platform.isMac,
                    pageOwnsScrolling: entry.type == "canvas",
                    reloadID: webReloadID, loading: $webLoading, loadError: $error,
                    onLoad: { if webEntry?.id == entry.id { current = entry } },
                    onTap: toggleBars
                )
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { contentFrame = $0 }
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
        } else if current.isText {
            ScrollView {
                Group {
                    if let document {
                        MarkdownView(document: document)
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
            .onTapGesture { toggleBars() }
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

    /// A canvas takes taps itself (selecting frames, its zoom buttons), so they never hide the bars.
    private func toggleBars() {
        if !Platform.isMac && current.type != "canvas" { barsHidden.toggle() }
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
            if entry.usesWebView {
                if force { webReloadID += 1 }
                // Keep the displayed revision until its replacement finishes navigating.
                webEntry = entry
                if current.id == entry.id { current = entry }
            } else {
                webEntry = nil
                current = entry
                webLoading = false
            }
            if force || !entry.usesWebView { error = nil }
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
    var usesWebView: Bool { !isText && purgedAt == nil }
}
