import SwiftUI

/// An artifact opened full screen. A tap on the page hides or shows the bars.
/// HTML, images, PDFs and media load the stored file the viewer serves;
/// markdown and text are fetched and shown natively.
struct ArtifactView: View {
    let entry: FeedEntry
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var barsHidden = false
    @State private var text: String?
    @State private var document: MarkdownDocument?
    @State private var error: String?

    private var isText: Bool { ["markdown", "text", "agentuse"].contains(entry.type) }

    var body: some View {
        NavigationStack {
            content
                .ignoresSafeArea(edges: barsHidden ? .all : [])
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: { Image(systemName: "xmark") }
                            .accessibilityLabel("Close")
                    }
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text(entry.title).font(.ui(.subheadline).weight(.semibold)).lineLimit(1)
                            Text("\(entry.projectName) · rev \(entry.rev) · \(entry.submittedAt.shortAge)")
                                .font(.ui(.caption))
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                    if let client = model.client {
                        ToolbarItem(placement: .topBarTrailing) {
                            ShareLink(item: client.permalink(entry)) { Image(systemName: "square.and.arrow.up") }
                                .accessibilityLabel("Share the viewer link")
                        }
                        ToolbarItem(placement: .bottomBar) {
                            Link(destination: client.permalink(entry)) {
                                Label("Open in the viewer", systemImage: "safari")
                            }
                        }
                    }
                }
                .toolbar(barsHidden ? .hidden : .visible, for: .navigationBar, .bottomBar)
                .statusBarHidden(barsHidden)
                .animation(.easeInOut(duration: 0.2), value: barsHidden)
        }
    }

    @ViewBuilder private var content: some View {
        if let client = model.client {
            if isText {
                ScrollView {
                    Group {
                        if let document {
                            MarkdownView(document: document)
                        } else if let text {
                            Text(text)
                                .textSelection(.enabled)
                        } else if let error {
                            Text(error).foregroundStyle(Theme.secondaryText)
                        } else {
                            ProgressView()
                        }
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
                .onTapGesture { barsHidden.toggle() }
                .task {
                    do {
                        let source = try await client.text(of: entry)
                        if entry.type == "markdown" {
                            let base = client.storeURL(entry).appending(path: entry.entry)
                            document = await Task.detached { MarkdownDocument(source: source, base: base) }.value
                        } else {
                            text = source
                        }
                    } catch { self.error = error.localizedDescription }
                }
            } else {
                ArtifactWebView(url: client.storeURL(entry)) { barsHidden.toggle() }
            }
        }
    }

}
