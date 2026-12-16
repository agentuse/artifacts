import SwiftUI

/// The list to skim and one handback open at a time. NavigationSplitView puts
/// them side by side where there's room (iPad, iPhone Duo open like a book)
/// and pushes the handback on a phone, the same split as the web Inbox.
struct InboxView: View {
    let openRequest: String?
    @Environment(AppModel.self) private var model
    @State private var selection: String?
    @State private var showAllDone = false
    /// Project view: the project whose handbacks are listed; nil lists the projects.
    @State private var openProject: String?
    @AppStorage("artifacts.inbox.collapsed") private var collapsedSections = ""
    /// Where the Mac list's content starts. macOS versions inset rows and
    /// headers differently, so headers follow the group picker's real edge.
    @State private var contentLeading: CGFloat?
    @AppStorage("artifacts.inbox.view") private var grouping: InboxGrouping = .status
    @Environment(\.horizontalSizeClass) private var sizeClass
    private static let doneShown = 5

    var body: some View {
        NavigationSplitView {
            list
                // The count is on the tab's badge and the section header; a
                // toolbar pill got a second glass bubble around it.
                .navigationTitle(projectSection?.title ?? "Inbox")
                .toolbar {
                    if projectSection != nil, !Platform.isMac {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Projects", systemImage: "chevron.left", action: closeProject)
                        }
                    }
                }
                // Wide enough that a row's title and project line don't wrap.
                .navigationSplitViewColumnWidth(min: 320, ideal: Platform.isMac ? 420 : 380, max: 560)
                .macHidesNavigationBar()
        } detail: {
            if let id = selection, let handback = model.handback(id: id) {
                HandbackDetailView(handback: handback, order: order, select: { selection = $0 }, close: { selection = nil })
                    // A fresh view per handback: its card height and answer form don't carry over.
                    .id(handback.id)
            } else {
                ContentUnavailableView("Pick a handback", systemImage: "tray", description: Text("What an agent needs from you opens here."))
            }
        }
        .overlay(alignment: .bottom) {
            if let undone = model.undoDismiss {
                UndoToast(title: undone.title) {
                    Task { await model.setDismissed(undone, false) }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let error = model.error {
                Label(error, systemImage: "wifi.exclamationmark")
                    .font(.ui(.subheadline))
                    .foregroundStyle(Studio.slate)
                    .padding(12)
                    .frame(maxWidth: .infinity)
                    .background(Studio.surface)
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.undoDismiss?.id)
        // Undo is offered for a few seconds, then the toast goes.
        .task(id: model.undoDismiss?.id) {
            guard model.undoDismiss != nil else { return }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if !Task.isCancelled { model.undoDismiss = nil }
        }
        // Where the list and the handback sit side by side (iPad, the open
        // Duo), never leave the handback side blank: open the first one
        // waiting, as the web Inbox does on desktop. On a phone the list stays.
        .onChange(of: openFirstKey, initial: true) { _, _ in
            guard sizeClass == .regular, selection == nil, model.openRequest == nil, let first = order.first ?? sections.first?.items.first else { return }
            selection = first.id
        }
        // A viewer link or tapped notification opens its handback.
        .onChange(of: openRequest, initial: true) { _, id in
            guard let id, model.openRequest == id else { return }
            selection = id
            model.openRequest = nil
        }
        .onChange(of: grouping) { openProject = nil }
        .reloadCommand { await model.refresh(force: true) }
    }

    /// The open row: a wash with an ink bar, the same on iPad and the Mac.
    /// Replaces the tint fill, which in dark mode is a light ink under white text.
    private func rowBackground(isOpen: Bool) -> some View {
        (isOpen ? Studio.wash : Studio.surface)
            .overlay(alignment: .leading) {
                if isOpen && sizeClass == .regular { Studio.ink.frame(width: 3) }
            }
    }

    /// Changes when it's worth checking for an empty handback side again.
    private var openFirstKey: String {
        "\(sizeClass == .regular)|\(selection ?? "")|\(order.first?.id ?? "")"
    }

    private func dismiss(_ handback: Handback) {
        if selection == handback.id { selection = nil }
        Task { await model.setDismissed(handback, true) }
    }

    private var sections: [InboxSection] { model.sections(grouping) }

    private func shown(_ section: InboxSection) -> [Handback] {
        section.folds && !showAllDone ? Array(section.items.prefix(Self.doneShown)) : section.items
    }

    /// The open project's section, or nil on the project list and in the other views.
    private var projectSection: InboxSection? {
        guard grouping == .project, let openProject else { return nil }
        return sections.first { $0.id == openProject }
    }

    private var listsProjects: Bool { grouping == .project && projectSection == nil }

    private var listedSections: [InboxSection] { projectSection.map { [$0] } ?? sections }

    /// The project replaces the list in place, so the system's swipe back doesn't cover it.
    private var edgeSwipeBack: some Gesture {
        DragGesture(minimumDistance: 24).onEnded { drag in
            guard drag.startLocation.x < 32, drag.translation.width > 80, abs(drag.translation.height) < 60 else { return }
            closeProject()
        }
    }

    private func closeProject() { withAnimation(.snappy(duration: 0.2)) { openProject = nil } }

    private var collapsedIDs: Set<String> { Set(collapsedSections.split(separator: ",").map(String.init)) }

    private func isCollapsed(_ section: InboxSection) -> Bool {
        grouping != .project && collapsedIDs.contains(section.id)
    }

    private func toggle(_ section: InboxSection) {
        withAnimation(.snappy(duration: 0.2)) {
            collapsedSections = collapsedIDs.symmetricDifference([section.id]).sorted().joined(separator: ",")
        }
    }

    /// What up and down step through: the list as shown, plus a collapsed
    /// section while the open handback is in it.
    private var order: [Handback] {
        listedSections
            .filter { section in !isCollapsed(section) || section.items.contains { $0.id == selection } }
            .flatMap(shown)
    }

    private var groupingPicker: some View {
        Picker("Group by", selection: $grouping) {
            ForEach(InboxGrouping.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    /// On the Mac the header pins over the rows, so it carries the list's own
    /// colour and lines up with the picker and the rows.
    @ViewBuilder private func sectionHeader(_ section: InboxSection) -> some View {
        if Platform.isMac {
            headerControl(section)
                .visualEffect { [contentLeading] content, proxy in
                    content.offset(x: contentLeading.map { $0 - proxy.frame(in: .global).minX } ?? 0)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Studio.surface)
                .listRowInsets(EdgeInsets())
        } else if grouping != .project {
            headerControl(section).padding(.leading, -4)
        }
    }

    /// A project's header leads back to the projects; the others fold their rows.
    @ViewBuilder private func headerControl(_ section: InboxSection) -> some View {
        if grouping == .project {
            VStack(alignment: .leading, spacing: 8) {
                Button(action: closeProject) {
                    Label("Projects", systemImage: "chevron.left")
                        .labelStyle(BackLabelStyle())
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                SectionTitle(section.title, count: section.items.count)
            }
            .textCase(nil)
        } else {
            let collapsed = isCollapsed(section)
            Button { toggle(section) } label: {
                HStack(spacing: 8) {
                    SectionTitle(section.title, count: section.items.count)
                    Image(systemName: "chevron.down")
                        .font(.ui(.caption).weight(.semibold))
                        .foregroundStyle(Studio.mute)
                        .rotationEffect(.degrees(collapsed ? -90 : 0))
                }
                .frame(maxWidth: .infinity, minHeight: Platform.isMac ? 28 : 36, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
        }
    }

    private var projectRows: some View {
        ForEach(sections) { project in
            Button {
                withAnimation(.snappy(duration: 0.2)) { openProject = project.id }
            } label: {
                ProjectRow(project: project)
            }
            .macListInsets()
            .listRowBackground(rowBackground(isOpen: sizeClass == .regular && project.items.contains { $0.id == selection }))
            .focusEffectDisabled()
            .listRowSeparatorTint(Studio.line)
        }
    }

    private var list: some View {
        ScrollViewReader { scroll in
            rows.onChange(of: projectSection?.id) { left, opened in
                // Back among many projects: at the one just left, not the top.
                guard opened == nil, let left else { return }
                Task { scroll.scrollTo(left, anchor: .center) }
            }
        }
    }

    private var rows: some View {
        List(selection: $selection) {
            if model.loaded && model.visible.isEmpty {
                ContentUnavailableView("No handbacks yet", systemImage: "tray", description: Text("Agents post one when they finish or need you."))
                    .listRowBackground(Color.clear)
            }
            if !model.visible.isEmpty {
                groupingPicker
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { contentLeading = $0 }
                .padding(.top, Platform.isMac ? 12 : 0)
                .padding(.bottom, Platform.isMac ? (listsProjects ? 12 : 4) : 0)
                .padding(.horizontal, Platform.isMac ? 16 : 0)
                .listRowSeparator(Platform.isMac ? .hidden : .automatic)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            if listsProjects { Section { projectRows } }
            ForEach(listsProjects ? [] : listedSections) { section in
                Section {
                    ForEach(isCollapsed(section) ? [] : shown(section)) { handback in
                        InboxRow(handback: handback, time: grouping == .status ? handback.createdAt : handback.updatedAt,
                                  showsProject: grouping != .project)
                            .macListInsets()
                            .tag(handback.id)
                            .listRowBackground(rowBackground(isOpen: selection == handback.id))
                            .focusEffectDisabled()
                            .listRowSeparatorTint(Studio.line)
                            .swipeActions(edge: .trailing) {
                                // Answered in the terminal, or nothing to say: out of the way, agent not told.
                                if handback.needsYou {
                                    Button("Dismiss") { dismiss(handback) }
                                        .tint(.gray)
                                } else if handback.state == .dismissed {
                                    Button("Back to Needs you") { Task { await model.setDismissed(handback, false) } }
                                        .tint(Studio.ink)
                                }
                            }
                    }
                    if section.folds && !isCollapsed(section) && section.items.count > Self.doneShown {
                        Button(showAllDone ? "Show fewer" : "Show \(section.items.count - Self.doneShown) more") {
                            showAllDone.toggle()
                        }
                        .font(.ui(.subheadline).weight(.semibold))
                        .foregroundStyle(Studio.ink)
                        .macListInsets()
                        .listRowBackground(Studio.surface)
                    }
                } header: {
                    sectionHeader(section)
                }
            }
        }
        .simultaneousGesture(edgeSwipeBack, isEnabled: projectSection != nil && !Platform.isMac)
        // Each project, and the project list, starts at its own top.
        .id(projectSection?.id)
        .inboxListStyle()
        .scrollContentBackground(.hidden)
        .background(Platform.isMac ? Studio.surface : Studio.ground)
        .overlay {
            if !model.loaded && model.error == nil { ProgressView() }
        }
        .refreshable { await model.refresh(force: true) }
    }
}

private struct BackLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.ui(.footnote).weight(.semibold))
            configuration.title.font(.ui(.subheadline).weight(.medium))
        }
        .foregroundStyle(Studio.slate)
    }
}

/// One project in the Project view: how much is in it, what waits on the
/// user and its latest handback, on the same grid as `InboxRow`.
struct ProjectRow: View {
    let project: InboxSection

    private var waiting: Int { project.items.count(where: \.needsYou) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: InboxRow.dotGap) {
            StatusDot(kind: waiting > 0 ? .waiting : .done)
                .frame(width: InboxRow.dotWidth)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    (Text(project.title)
                        .font(.ui(.body).weight(waiting > 0 ? .semibold : .medium))
                        .foregroundStyle(Studio.ink)
                        + Text("  \(project.items.count)")
                        .font(.ui(.footnote).monospacedDigit())
                        .foregroundStyle(Studio.mute))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let latest = project.items.first {
                        Text(latest.updatedAt.shortAge)
                            .font(.ui(.subheadline).monospacedDigit())
                            .foregroundStyle(Studio.mute)
                    }
                    Image(systemName: "chevron.right")
                        .font(.ui(.caption).weight(.semibold))
                        .foregroundStyle(Studio.mute)
                        .accessibilityHidden(true)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if waiting > 0 {
                        Text(waiting == 1 ? "1 needs you" : "\(waiting) need you")
                            .font(.ui(.subheadline, design: .serif).weight(.medium))
                            .italic()
                            .foregroundStyle(Studio.wait)
                            .fixedSize()
                    }
                    if let latest = project.items.first {
                        Text(latest.title)
                            .font(.ui(.subheadline))
                            .foregroundStyle(Studio.slate)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.vertical, Platform.isMac ? 10 : 4)
        .contentShape(Rectangle())
        .alignmentGuide(.listRowSeparatorLeading) { _ in InboxRow.dotWidth + InboxRow.dotGap }
        .accessibilityElement(children: .combine)
    }
}

struct InboxRow: View {
    let handback: Handback
    /// Posted in the Status view, last changed in the ones sorted by that.
    let time: Date
    /// Off under a project's own header, which already names it.
    var showsProject = true
    static let dotWidth: CGFloat = 16
    static let dotGap: CGFloat = 10

    /// One grid for every row, waiting or finished: the dot, then the title
    /// with its age, then whatever the row has to say under the title.
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.dotGap) {
            StatusDot(kind: dot)
                .frame(width: Self.dotWidth)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    // The title identifies the row: it wraps, it is never cut.
                    Text(handback.title)
                        .font(.ui(.body).weight(titleWeight))
                        .foregroundStyle(isFinished ? Studio.slate : Studio.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    age
                }
                details
            }
        }
        .padding(.vertical, Platform.isMac ? 10 : 4)
        .alignmentGuide(.listRowSeparatorLeading) { _ in Self.dotWidth + Self.dotGap }
    }

    private var isFinished: Bool { !handback.needsYou && handback.state != .answered }

    private var titleWeight: Font.Weight {
        if handback.needsYou { return .semibold }
        return isFinished ? .regular : .medium
    }

    private var dot: StatusDot.Kind {
        if handback.state == .answered { return .answered }
        if handback.status == .failed { return .failed }
        return handback.needsYou ? .waiting : .done
    }

    @ViewBuilder private var details: some View {
        if handback.needsYou {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                StatusWord(status: handback.status)
                Text(question)
                    .font(.ui(.subheadline))
                    .foregroundStyle(Studio.slate)
                    .lineLimit(1)
            }
            if let origin = showsProject ? handback.origin : AgentName.display(handback.agent), !origin.isEmpty {
                Text(origin)
                    .font(.ui(.footnote))
                    .foregroundStyle(Studio.mute)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } else if handback.state == .answered {
            if let reply = handback.replies.last {
                answer(reply)
                    .font(.ui(.subheadline))
                    .foregroundStyle(Studio.slate)
                    .lineLimit(1)
            }
        } else if handback.status == .failed || handback.state == .dismissed {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if handback.status == .failed { StatusWord(status: .failed) }
                if handback.state == .dismissed {
                    Text(handback.setAside.chip)
                        .font(.ui(.footnote))
                        .foregroundStyle(Studio.mute)
                }
            }
        }
    }

    private var age: some View {
        Text(time.shortAge)
            .font(.ui(.subheadline).monospacedDigit())
            .foregroundStyle(Studio.mute)
    }

    private var question: String {
        let open = handback.unansweredAsks
        guard let first = open.first else { return handback.summary }
        return open.count > 1 ? "\(first.question) +\(open.count - 1)" : first.question
    }

    private func answer(_ reply: HandbackReply) -> Text {
        let ask = handback.asks.first { $0.id == reply.askId }
        let label = reply.optionId.flatMap { id in ask?.options.first { $0.id == id }?.label }
        var text = Text("You: ").foregroundStyle(Studio.green)
        if let label { text = text + Text(label).foregroundStyle(Studio.ink) }
        if let note = reply.text, !note.isEmpty { text = text + Text(label == nil ? "“\(note)”" : " · “\(note)”") }
        if reply.sketch != nil { text = text + Text(label == nil && (reply.text ?? "").isEmpty ? "a drawing" : " + drawing") }
        return text + Text(" · \(reply.deliveryLabel.lowercased())")
    }
}

extension View {
    /// Rows on the Mac share one side margin with the group picker and headers.
    @ViewBuilder func macListInsets() -> some View {
        if Platform.isMac { listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)) } else { self }
    }

    /// The Mac draws the list plain on white, like Mail's message list; the
    /// grey grouped list read as a phone screen stretched across a window.
    @ViewBuilder func inboxListStyle() -> some View {
        if Platform.isMac { listStyle(.plain) } else { listStyle(.insetGrouped) }
    }

    /// The Mac window already names the tab in its toolbar, so a navigation
    /// bar under it, with "Inbox" again and the sidebar button, was a second
    /// header. The list and the handback start right under the tabs.
    @ViewBuilder func macHidesNavigationBar() -> some View {
        if Platform.isMac {
            toolbar(.hidden, for: .navigationBar).toolbar(removing: .sidebarToggle)
        } else {
            self
        }
    }

    /// The Artifacts bar keeps search and the project filter on the Mac but
    /// not the title: the header already names the tab.
    @ViewBuilder func macDropsTitle() -> some View {
        if Platform.isMac {
            navigationBarTitleDisplayMode(.inline).toolbar(removing: .title)
        } else {
            self
        }
    }

    /// A settings form or a feed list at a reading width on the Mac, instead
    /// of rows stretched across the whole window.
    @ViewBuilder func macReadableWidth() -> some View {
        if Platform.isMac {
            // Margins on the content, not a narrower list, so the toolbar and
            // the scroll area still span the window.
            GeometryReader { proxy in
                contentMargins(.horizontal, max(20, (proxy.size.width - 760) / 2), for: .scrollContent)
            }
        } else {
            self
        }
    }
}

struct UndoToast: View {
    let title: String
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text("Dismissed “\(title)”")
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Undo", action: undo)
                .font(.ui(.headline))
                .underline()
                .frame(minHeight: 44)
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.vertical, 4)
        .foregroundStyle(Studio.onFill)
        .tint(Studio.onFill)
        .background(Studio.fill, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 16, y: 8)
        .frame(maxWidth: 560)
        .accessibilityElement(children: .contain)
    }
}
