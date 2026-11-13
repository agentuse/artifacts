import SwiftUI

/// The list to skim and one handback open at a time. NavigationSplitView puts
/// them side by side where there's room (iPad, iPhone Duo open like a book)
/// and pushes the handback on a phone, the same split as the web Inbox.
struct InboxView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: String?
    @State private var showAllDone = false
    private static let doneShown = 5

    var body: some View {
        NavigationSplitView {
            list
                // The count is on the tab's badge and the section header; a
                // toolbar pill got a second glass bubble around it.
                .navigationTitle("Inbox")
        } detail: {
            if let id = selection, let handback = model.handback(id: id) {
                HandbackDetailView(handback: handback, order: order, select: { selection = $0 })
                    // A fresh view per handback: its card height and answer form don't carry over.
                    .id(handback.id)
            } else {
                ContentUnavailableView("Pick a handback", systemImage: "tray", description: Text("What an agent needs from you opens here."))
            }
        }
        // A tapped notification opens its handback.
        .onChange(of: model.openRequest, initial: true) { _, id in
            guard let id else { return }
            selection = id
            model.openRequest = nil
        }
    }

    private var doneRows: [Handback] {
        showAllDone ? model.done : Array(model.done.prefix(Self.doneShown))
    }

    /// What up and down step through: the list as shown.
    private var order: [Handback] { model.waiting + model.answered + doneRows }

    @ViewBuilder private var list: some View {
        List(selection: $selection) {
            if let error = model.error {
                Section {
                    Label(error, systemImage: "wifi.exclamationmark")
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            if model.loaded && model.visible.isEmpty {
                ContentUnavailableView("No handbacks yet", systemImage: "tray", description: Text("Agents post one when they finish or need you."))
                    .listRowBackground(Color.clear)
            }
            if !model.waiting.isEmpty {
                Section("Needs you · \(model.waiting.count)") {
                    ForEach(model.waiting) { InboxRow(handback: $0).tag($0.id) }
                }
            }
            if !model.answered.isEmpty {
                Section("You answered · \(model.answered.count)") {
                    ForEach(model.answered) { InboxRow(handback: $0).tag($0.id) }
                }
            }
            if !model.done.isEmpty {
                Section("Done · \(model.done.count)") {
                    ForEach(doneRows) { InboxRow(handback: $0).tag($0.id) }
                    if model.done.count > Self.doneShown {
                        Button(showAllDone ? "Show fewer" : "Show \(model.done.count - Self.doneShown) more") {
                            showAllDone.toggle()
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if !model.loaded && model.error == nil { ProgressView() }
        }
        .refreshable { await model.refresh() }
    }
}

struct InboxRow: View {
    let handback: Handback

    var body: some View {
        if handback.needsYou || handback.state == .answered {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                mark
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        // The title identifies the row: it wraps, it is never cut.
                        Text(handback.title)
                            .font(.headline.weight(handback.needsYou ? .semibold : .medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        age
                    }
                    if handback.needsYou {
                        HStack(spacing: 8) {
                            StatusChip(status: handback.status)
                            Text(question)
                                .lineLimit(1)
                        }
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                        Text(handback.origin)
                            .font(.footnote)
                            .foregroundStyle(Theme.tertiaryText)
                    } else if let reply = handback.replies.last {
                        answer(reply)
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.vertical, 4)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if handback.status == .failed { StatusChip(status: .failed) }
                Text(handback.title)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                age
            }
        }
    }

    /// Decoration: the section header already says needs you or answered.
    private var mark: some View {
        Image(systemName: handback.needsYou ? "diamond.fill" : "checkmark")
            .font(handback.needsYou ? .caption2 : .footnote.weight(.bold))
            .foregroundStyle(handback.needsYou ? Theme.waitMark : Theme.accent)
            .frame(width: 16)
            .accessibilityHidden(true)
    }

    private var age: some View {
        Text(handback.createdAt.shortAge)
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(Theme.tertiaryText)
    }

    private var question: String {
        let open = handback.unansweredAsks
        guard let first = open.first else { return handback.summary }
        return open.count > 1 ? "\(first.question) +\(open.count - 1)" : first.question
    }

    private func answer(_ reply: HandbackReply) -> Text {
        let ask = handback.asks.first { $0.id == reply.askId }
        let label = reply.optionId.flatMap { id in ask?.options.first { $0.id == id }?.label }
        var text = Text("You: ")
        if let label { text = text + Text(label).bold().foregroundStyle(.primary) }
        if let note = reply.text, !note.isEmpty { text = text + Text(label == nil ? "“\(note)”" : " · “\(note)”") }
        return text + Text(" · \(reply.deliveryLabel.lowercased())")
    }
}
