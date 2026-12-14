import SwiftUI

/// Every artifact agents submitted, newest first, grouped by day. The project
/// and tag filters go to the server, so they reach past the 60 loaded; search
/// runs over what's loaded. Polled while the app is in front,
/// like the web feed: a 304 costs one request and changes nothing.
struct FeedView: View {
    let openProject: String?
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var etag: String?
    @State private var entries: [FeedEntry] = []
    @State private var pinned: [FeedEntry] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var pinError: String?
    @State private var query = ""
    @State private var projectFacets: [ProjectFacet] = []
    @State private var tagFacets: [TagFacet] = []
    /// The project id the list is filtered to.
    @State private var project: String?
    @State private var tag: String?
    @State private var requestID = 0
    @State private var activeReloadFilters: [String?]?
    /// List rows or preview cards; kept across launches.
    @AppStorage("artifacts.feedLayout") private var layout: Layout = .list

    enum Layout: String { case list, cards }

    var body: some View {
        NavigationStack {
            Group {
                if layout == .cards, let client = model.client {
                    ScrollView {
                        if let error { errorLabel(error).padding(.horizontal, 16) }
                        if isFiltered { activeFilter.padding(.horizontal, 16) }
                        FeedCardGrid(sections: sections, client: client, open: model.read, actions: pinButton)
                        if isEmpty { ContentUnavailableView.search(text: query) }
                    }
                    .background(Studio.ground)
                } else {
                    List {
                        if let error { errorLabel(error) }
                        if isFiltered { activeFilter.listRowBackground(Color.clear).listRowInsets(EdgeInsets()) }
                        ForEach(sections, id: \.title) { section in
                            Section {
                                ForEach(section.entries) { row($0).listRowBackground(Studio.surface).listRowSeparatorTint(Studio.line) }
                            } header: {
                                SectionTitle(section.title).padding(.leading, -4)
                            }
                        }
                        if isEmpty {
                            ContentUnavailableView.search(text: query)
                                .listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .studioList()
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
                        // Submenus, not menu-style pickers: under the Mac idiom a menu
                        // picker turns into a pop-up button and the Tag one never showed.
                        Menu {
                            Picker("Project", selection: $project) {
                                Text("All projects").tag(String?.none)
                                ForEach(projects, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Text("Project")
                            Text(project.map { id in projects.first { $0.id == id }?.name ?? "This project" } ?? "All projects")
                        }
                        Menu {
                            Picker("Tag", selection: $tag) {
                                Text("Any tag").tag(String?.none)
                                ForEach(tags, id: \.tag) { facet in
                                    Text("\(facet.tag)  \(facet.count)").tag(String?.some(facet.tag))
                                }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Text("Tag")
                            Text(tag ?? "Any tag")
                        }
                        if isFiltered {
                            Button("Clear filters", systemImage: "xmark.circle", action: clearFilters)
                        }
                    } label: {
                        Label(filterLabel, systemImage: !isFiltered
                              ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                }
            }
            .overlay { if !loaded && error == nil { ProgressView() } }
            // Restarts on a new filter, so the list asks the server for it at once.
            .task(id: [scenePhase == .active ? "active" : "", project ?? "", tag ?? "", String(model.feedVersion)]) {
                while scenePhase == .active && !Task.isCancelled {
                    if activeReloadFilters != [project, tag] { await load() }
                    try? await Task.sleep(for: .seconds(5))
                }
            }
            // Initial too: on a phone this tab may first appear because a project link opened it.
            .onChange(of: openProject, initial: true) { _, id in
                guard let id, model.openProject == id else { return }
                project = id
                tag = nil
                query = ""
                model.openProject = nil
            }
            .alert("The pin didn't change", isPresented: Binding(
                get: { pinError != nil },
                set: { if !$0 { pinError = nil } }
            )) {
                Button("OK") {}
            } message: {
                Text(pinError ?? "")
            }
            .refreshable { await load(force: true) }
        }
        .reloadCommand { await load(force: true) }
    }

    private var isFiltered: Bool { project != nil || tag != nil }

    private func clearFilters() {
        project = nil
        tag = nil
    }

    /// The toolbar icon alone didn't say which filter hid the rest of the feed.
    private var activeFilter: some View {
        HStack {
            Text("Showing \(filterLabel)")
                .font(.ui(.subheadline))
                .foregroundStyle(Studio.slate)
                .lineLimit(1)
            Spacer()
            Button("Clear", action: clearFilters)
                .buttonStyle(.pill(.secondary))
                .frame(minHeight: 44)
        }
    }

    private func errorLabel(_ error: String) -> some View {
        Label(error, systemImage: "wifi.exclamationmark")
            .font(.ui(.subheadline))
            .foregroundStyle(Studio.slate)
    }

    private var isEmpty: Bool { loaded && sections.isEmpty && error == nil }

    /// Pinned first, then a section per day; the same sections in both layouts.
    private var sections: [(title: String, entries: [FeedEntry])] {
        (filteredPinned.isEmpty ? [] : [("Pinned", filteredPinned)]) + days
    }

    private func row(_ entry: FeedEntry) -> some View {
        Button { model.read(entry) } label: {
            HStack(spacing: 12) {
                TypeTile(type: entry.type)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).font(.ui(.headline)).foregroundStyle(Studio.ink)
                    Text("\(entry.projectName) · \(entry.submittedAt.shortAge)\(entry.purgedAt == nil ? "" : " · Deleted")")
                        .font(.ui(.footnote))
                        .foregroundStyle(Studio.mute)
                }
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        // Titles in the label colour, not the tint: a list of green titles read as links.
        .buttonStyle(.plain)
        .contextMenu { pinButton(entry) }
        .swipeActions(edge: .leading) { pinButton(entry).tint(Studio.ink) }
    }

    private func isPinned(_ entry: FeedEntry) -> Bool {
        pinned.contains { $0.projectId == entry.projectId && $0.slug == entry.slug }
    }

    private func pinButton(_ entry: FeedEntry) -> some View {
        let isOn = isPinned(entry)
        return Button(isOn ? "Unpin" : "Pin to top", systemImage: isOn ? "pin.slash" : "pin") {
            Task { await setPinned(entry, !isOn) }
        }
    }

    /// Moves the row at once, then puts it back if the Mac refuses.
    private func setPinned(_ entry: FeedEntry, _ pin: Bool) async {
        guard let client = model.client else { return }
        let before = (entries: entries, pinned: pinned)
        let same = { (other: FeedEntry) in other.projectId == entry.projectId && other.slug == entry.slug }
        if pin {
            entries.removeAll(where: same)
            pinned.append(entry)
        } else {
            pinned.removeAll(where: same)
            entries.append(entry)
        }
        do {
            try await client.setPinned(entry, pin)
            await load()
        } catch {
            entries = before.entries
            pinned = before.pinned
            pinError = error.localizedDescription
        }
    }

    private func load(force: Bool = false) async {
        guard let client = model.client else { return }
        let filters = [project, tag]
        requestID += 1
        let currentRequest = requestID
        if force { activeReloadFilters = filters }
        defer { if currentRequest == requestID { activeReloadFilters = nil } }
        do {
            let fresh = try await client.feed(project: project, tag: tag, etag: force ? nil : etag)
            guard currentRequest == requestID, filters == [project, tag], !Task.isCancelled else { return }
            if let fresh {
                entries = fresh.page.entries
                pinned = fresh.page.pinned ?? []
                projectFacets = fresh.page.projects
                tagFacets = fresh.page.tags
                etag = fresh.etag
            }
            error = nil
        } catch {
            guard currentRequest == requestID, filters == [project, tag] else { return }
            // Leaving the app cancels the request; that isn't a failure to show.
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
        loaded = true
    }

    private func matches(_ entry: FeedEntry) -> Bool {
        (project == nil || entry.projectId == project) &&
            (tag.map(entry.tags.contains) ?? true) &&
            (query.isEmpty || entry.title.localizedCaseInsensitiveContains(query) || entry.tags.contains { $0.localizedCaseInsensitiveContains(query) })
    }

    private var filteredPinned: [FeedEntry] { pinned.filter(matches) }

    private var projects: [(id: String, name: String)] {
        var list = projectFacets.map { (id: $0.projectId, name: $0.projectName) }.sorted { $0.name < $1.name }
        // A project link can name one the server hasn't answered for yet.
        if let project, !list.contains(where: { $0.id == project }) { list.append((id: project, name: "This project")) }
        return list
    }

    private var tags: [TagFacet] {
        guard let tag, !tagFacets.contains(where: { $0.tag == tag }) else { return tagFacets }
        return tagFacets + [TagFacet(tag: tag, count: 0)]
    }

    private var filterLabel: String {
        let projectName = project.map { id in projects.first { $0.id == id }?.name ?? "This project" }
        let parts = [projectName, tag.map { "#\($0)" }].compactMap { $0 }
        return parts.isEmpty ? "Filter" : parts.joined(separator: " · ")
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
            .font(.ui(.body).weight(.medium))
            .foregroundStyle(Studio.slate)
            .frame(width: 44, height: 44)
            .background(Studio.wash, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch type {
        case "html": "chevron.left.forwardslash.chevron.right"
        case "video": "play"
        case "audio": "waveform"
        case "png", "jpg", "webp": "photo"
        case "pdf": "doc.richtext"
        case "markdown", "text", "agentuse": "doc.text"
        default: "doc"
        }
    }
}
