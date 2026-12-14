import SwiftUI

/// The list to skim and one handback open at a time. NavigationSplitView puts
/// them side by side where there's room (iPad, iPhone Duo open like a book)
/// and pushes the handback on a phone, the same split as the web Inbox.
struct InboxView: View {
    let openRequest: String?
    @Environment(AppModel.self) private var model
    @State private var selection: String?
    @State private var showAllDone = false
    @AppStorage("artifacts.inbox.view") private var grouping: InboxGrouping = .status
    @Environment(\.horizontalSizeClass) private var sizeClass
    private static let doneShown = 5

    var body: some View {
        NavigationSplitView {
            list
                // The count is on the tab's badge and the section header; a
                // toolbar pill got a second glass bubble around it.
                .navigationTitle("Inbox")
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
            guard sizeClass == .regular, selection == nil, model.openRequest == nil, let first = order.first else { return }
            selection = first.id
        }
        // A viewer link or tapped notification opens its handback.
        .onChange(of: openRequest, initial: true) { _, id in
            guard let id, model.openRequest == id else { return }
            selection = id
            model.openRequest = nil
        }
        .reloadCommand { await model.refresh(force: true) }
    }

    /// The open row: a wash with an ink bar, the same on iPad and the Mac.
    /// Replaces the tint fill, which in dark mode is a light ink under white text.
    private func rowBackground(_ id: String) -> some View {
        (selection == id ? Studio.wash : Studio.surface)
            .overlay(alignment: .leading) {
                if selection == id && sizeClass == .regular { Studio.ink.frame(width: 3) }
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

    /// What up and down step through: the list as shown.
    private var order: [Handback] { sections.flatMap(shown) }

    private var groupingPicker: some View {
        Picker("Group by", selection: $grouping) {
            ForEach(InboxGrouping.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder private var list: some View {
        List(selection: $selection) {
            if model.loaded && model.visible.isEmpty {
                ContentUnavailableView("No handbacks yet", systemImage: "tray", description: Text("Agents post one when they finish or need you."))
                    .listRowBackground(Color.clear)
            }
            if !model.visible.isEmpty {
                groupingPicker
                .padding(.vertical, Platform.isMac ? 8 : 0)
                .padding(.horizontal, Platform.isMac ? 12 : 0)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            ForEach(sections) { section in
                Section {
                    ForEach(shown(section)) { handback in
                        InboxRow(handback: handback, time: grouping == .updated ? handback.updatedAt : handback.createdAt)
                            .tag(handback.id)
                            .listRowBackground(rowBackground(handback.id))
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
                    if section.folds && section.items.count > Self.doneShown {
                        Button(showAllDone ? "Show fewer" : "Show \(section.items.count - Self.doneShown) more") {
                            showAllDone.toggle()
                        }
                        .font(.ui(.subheadline).weight(.semibold))
                        .foregroundStyle(Studio.ink)
                        .listRowBackground(Studio.surface)
                    }
                } header: {
                    SectionTitle(section.title, count: section.items.count)
                        .padding(.leading, Platform.isMac ? 4 : -4)
                }
            }
        }
        .inboxListStyle()
        .studioList()
        .overlay {
            if !model.loaded && model.error == nil { ProgressView() }
        }
        .refreshable { await model.refresh(force: true) }
    }
}

struct InboxRow: View {
    let handback: Handback
    /// Posted, or last changed in the Updated view.
    let time: Date

    var body: some View {
        if handback.needsYou || handback.state == .answered {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                mark
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        // The title identifies the row: it wraps, it is never cut.
                        Text(handback.title)
                            .font(.ui(.headline).weight(handback.needsYou ? .semibold : .medium))
                            .foregroundStyle(Studio.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        age
                    }
                    if handback.needsYou {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            StatusWord(status: handback.status)
                            Text(question)
                                .font(.ui(.subheadline))
                                .foregroundStyle(Studio.slate)
                                .lineLimit(1)
                        }
                        Text(handback.origin)
                            .font(.ui(.footnote))
                            .foregroundStyle(Studio.mute)
                    } else if let reply = handback.replies.last {
                        answer(reply)
                            .font(.ui(.subheadline))
                            .foregroundStyle(Studio.slate)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.vertical, Platform.isMac ? 8 : 4)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                StatusDot(kind: handback.status == .failed ? .failed : .done)
                if handback.status == .failed { StatusWord(status: .failed) }
                if handback.state == .dismissed {
                    Text(handback.setAside.chip)
                        .font(.ui(.footnote).weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .foregroundStyle(Studio.slate)
                        .background(Studio.wash, in: Capsule())
                }
                Text(handback.title)
                    .foregroundStyle(Studio.slate)
                    .frame(maxWidth: .infinity, alignment: .leading)
                age
            }
        }
    }

    /// Decoration: the section header already says needs you or answered.
    private var mark: some View {
        StatusDot(kind: handback.needsYou ? (handback.status == .failed ? .failed : .waiting) : .answered)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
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
