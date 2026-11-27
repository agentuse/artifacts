import SwiftUI

/// Every artifact agents submitted, newest first, grouped by day. Search and
/// the project filter run over what's loaded. Polled while the app is in front,
/// like the web feed: a 304 costs one request and changes nothing.
struct FeedView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var etag: String?
    @State private var entries: [FeedEntry] = []
    @State private var pinned: [FeedEntry] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var query = ""
    /// The project id the list is filtered to.
    @State private var project: String?
    /// List rows or preview cards; kept across launches.
    @AppStorage("artifacts.feedLayout") private var layout: Layout = .list

    enum Layout: String { case list, cards }

    var body: some View {
        NavigationStack {
            Group {
                if layout == .cards, let client = model.client {
                    ScrollView {
                        if let error { errorLabel(error).padding(.horizontal, 16) }
                        FeedCardGrid(sections: sections, client: client) { model.openArtifact = $0 }
                        if isEmpty { ContentUnavailableView.search(text: query) }
                    }
                    .background(Color(.systemGroupedBackground))
                } else {
                    List {
                        if let error { errorLabel(error) }
                        ForEach(sections, id: \.title) { section in
                            Section(section.title) { ForEach(section.entries) { row($0) } }
                        }
                        if isEmpty {
                            ContentUnavailableView.search(text: query)
                                .listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .macReadableWidth()
                }
            }
            .navigationTitle("Artifacts")
            .macDropsTitle()
            .searchable(text: $query)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        layout = layout == .list ? .cards : .list
                    } label: {
                        Label(layout == .list ? "Show as cards" : "Show as list",
                              systemImage: layout == .list ? "square.grid.2x2" : "list.bullet")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Project", selection: $project) {
                            Text("All projects").tag(String?.none)
                            ForEach(projects, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                        }
                    } label: {
                        Label(projectName ?? "All projects", systemImage: "line.3.horizontal.decrease")
                    }
                }
            }
            .overlay { if !loaded && error == nil { ProgressView() } }
            .task(id: scenePhase == .active) {
                while scenePhase == .active && !Task.isCancelled {
                    await load()
                    try? await Task.sleep(for: .seconds(5))
                }
            }
            // Initial too: on a phone this tab may first appear because a project link opened it.
            .onChange(of: model.openProject, initial: true) { _, id in
                guard let id else { return }
                project = id
                query = ""
                model.openProject = nil
            }
            .refreshable {
                etag = nil
                await load()
            }
            .fullScreenCover(item: Bindable(model).openArtifact) { entry in
                // Keyed by artifact: another link opened over this one kept the old page's state.
                if let client = model.client {
                    ArtifactView(entry: entry, client: client).id("\(entry.projectId)/\(entry.slug)")
                }
            }
        }
    }

    private func errorLabel(_ error: String) -> some View {
        Label(error, systemImage: "wifi.exclamationmark")
            .font(.ui(.subheadline))
            .foregroundStyle(Theme.secondaryText)
    }

    private var isEmpty: Bool { loaded && sections.isEmpty && error == nil }

    /// Pinned first, then a section per day; the same sections in both layouts.
    private var sections: [(title: String, entries: [FeedEntry])] {
        (filteredPinned.isEmpty ? [] : [("Pinned", filteredPinned)]) + days
    }

    private func row(_ entry: FeedEntry) -> some View {
        Button { model.openArtifact = entry } label: {
            HStack(spacing: 12) {
                TypeTile(type: entry.type)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).font(.ui(.headline)).foregroundStyle(.primary)
                    Text("\(entry.projectName) · \(entry.submittedAt.shortAge)")
                        .font(.ui(.footnote))
                        .foregroundStyle(Theme.tertiaryText)
                }
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        // Titles in the label colour, not the tint: a list of green titles read as links.
        .buttonStyle(.plain)
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            if let fresh = try await client.feed(etag: etag) {
                entries = fresh.page.entries
                pinned = fresh.page.pinned ?? []
                etag = fresh.etag
            }
            error = nil
        } catch {
            // Leaving the app cancels the request; that isn't a failure to show.
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
        loaded = true
    }

    private func matches(_ entry: FeedEntry) -> Bool {
        (project == nil || entry.projectId == project) &&
            (query.isEmpty || entry.title.localizedCaseInsensitiveContains(query) || entry.tags.contains { $0.localizedCaseInsensitiveContains(query) })
    }

    private var filteredPinned: [FeedEntry] { pinned.filter(matches) }

    private var projects: [(id: String, name: String)] {
        let names = Dictionary((pinned + entries).map { ($0.projectId, $0.projectName) }) { first, _ in first }
        return names.map { (id: $0.key, name: $0.value) }.sorted { $0.name < $1.name }
    }

    private var projectName: String? {
        guard let project else { return nil }
        return projects.first { $0.id == project }?.name ?? "This project"
    }

    private var days: [(title: String, entries: [FeedEntry])] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: entries.filter(matches)) { calendar.startOfDay(for: $0.submittedAt) }
        return groups.keys.sorted(by: >).map { day in
            let title = calendar.isDateInToday(day) ? "Today"
                : calendar.isDateInYesterday(day) ? "Yesterday"
                : day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
            return (title, groups[day]!.sorted { $0.submittedAt > $1.submittedAt })
        }
    }
}

/// What kind of file an artifact is, at a glance.
struct TypeTile: View {
    let type: String

    var body: some View {
        Image(systemName: symbol)
            .font(.ui(.title3))
            .foregroundStyle(tint)
            .frame(width: 44, height: 44)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch type {
        case "html": "chevron.left.forwardslash.chevron.right"
        case "video": "play.fill"
        case "audio": "waveform"
        case "png", "jpg", "webp": "photo"
        case "pdf": "doc.richtext"
        case "markdown", "text", "agentuse": "doc.text"
        default: "doc"
        }
    }

    private var tint: Color {
        switch type {
        case "html": Theme.accent
        case "video", "audio": .red
        case "png", "jpg", "webp": .purple
        default: .blue
        }
    }
}
