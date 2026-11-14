import SwiftUI

/// One handback: what the agent did, what it asks, and its visual. Up and down
/// step through the list without going back to it.
struct HandbackDetailView: View {
    let handback: Handback
    let order: [Handback]
    let select: (String) -> Void
    /// Back to the list: used when a dismiss leaves nothing waiting.
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @State private var cardHeight: CGFloat = 120
    @State private var cardLoaded = false
    @State private var report: FeedEntry?

    private var index: Int? { order.firstIndex { $0.id == handback.id } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if handback.state == .superseded {
                    Text("Replaced by a newer handback from this agent.")
                        .font(.footnote)
                        .foregroundStyle(Theme.tertiaryText)
                }
                // The result itself leads, above the question.
                if !(handback.media ?? []).isEmpty, let client = model.client {
                    Panel { MediaGallery(handback: handback, client: client) }
                }
                if !handback.asks.isEmpty {
                    Panel {
                        ForEach(Array(handback.asks.enumerated()), id: \.element.id) { offset, ask in
                            if offset > 0 { Divider() }
                            AskView(handback: handback, ask: ask, reply: handback.reply(for: ask))
                        }
                    }
                }
                if handback.needsYou {
                    HStack(spacing: 12) {
                        Text("Answered it in the terminal, or nothing to say?")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Dismiss") { dismiss() }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                    }
                    .padding(.horizontal, 4)
                }
                if handback.state == .dismissed {
                    HStack(spacing: 12) {
                        Text("You dismissed this. The agent wasn't told; you can still answer it.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Back to Needs you") { Task { await model.setDismissed(handback, false) } }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                    }
                    .padding(.horizontal, 4)
                }
                if handback.hasHtml == true || handback.visualEntry != nil {
                    Panel {
                        Text("Visual")
                            .font(.footnote.weight(.semibold))
                            .textCase(.uppercase)
                            .foregroundStyle(Theme.tertiaryText)
                        if handback.hasHtml == true, let client = model.client {
                            CardWebView(url: client.cardURL(handback), height: $cardHeight, loaded: $cardLoaded)
                                .frame(height: cardHeight)
                                .opacity(cardLoaded ? 1 : 0)
                                .overlay { if !cardLoaded { ProgressView() } }
                                .accessibilityLabel("The agent's visual")
                        }
                        if let entry = handback.visualEntry {
                            Button {
                                report = entry
                            } label: {
                                Label("Open report: \(entry.title)", systemImage: "doc.text")
                                    .font(.body.weight(.medium))
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                        }
                    }
                }
                if !handback.did.isEmpty {
                    Panel {
                        DisclosureGroup("What it did · \(handback.did.count)") {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(handback.did, id: \.self) { line in
                                    Label {
                                        Text(line)
                                    } icon: {
                                        Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                    }
                                    .font(.subheadline)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 8)
                        }
                        .font(.headline)
                        .tint(.primary)
                    }
                }
                if !handback.links.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(handback.links, id: \.url) { link in
                            Link(destination: link.url) {
                                Label(link.label, systemImage: "arrow.up.right.square")
                                    .frame(minHeight: 44)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let index {
                    Text("\(index + 1) of \(order.count)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Theme.secondaryText)
                }
                Button { step(-1) } label: { Image(systemName: "chevron.up") }
                    .disabled((index ?? 0) <= 0)
                    .accessibilityLabel("Previous handback")
                Button { step(1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index.map { $0 >= order.count - 1 } ?? true)
                    .accessibilityLabel("Next handback")
            }
        }
        .fullScreenCover(item: $report) { entry in
            ArtifactView(entry: entry)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StatusChip(status: handback.status, muted: !handback.needsYou)
                Text("\(handback.origin) · \(handback.createdAt.shortAge)")
                    .font(.footnote)
                    .foregroundStyle(Theme.tertiaryText)
            }
            Text(handback.title)
                .font(.title2.bold())
                .fixedSize(horizontal: false, vertical: true)
            Text(handback.summary)
                .font(.body)
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(.horizontal, 4)
    }

    /// Out of Needs you, on to the next thing waiting (back to the list if none).
    private func dismiss() {
        let next = order.first { $0.id != handback.id && $0.needsYou }
        Task {
            await model.setDismissed(handback, true)
            if let next { select(next.id) } else { close() }
        }
    }

    private func step(_ by: Int) {
        guard let index, order.indices.contains(index + by) else { return }
        select(order[index + by].id)
    }
}

/// White on the grouped grey, as the web Inbox's B2 panels.
struct Panel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

/// One question. Tapping an option only selects it, so a note can go with it;
/// Send sends both. Once answered, the answer and its delivery replace the form.
struct AskView: View {
    let handback: Handback
    let ask: HandbackAsk
    let reply: HandbackReply?
    @Environment(AppModel.self) private var model
    @State private var selected: String?
    @State private var note = ""
    @State private var sending = false
    @State private var error: String?

    private var answerable: Bool { handback.state != .superseded && reply == nil }
    private var canSend: Bool { !sending && (selected != nil || !note.trimmingCharacters(in: .whitespaces).isEmpty) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ask.question)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            if ask.kind == .steps {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(ask.steps.enumerated()), id: \.offset) { i, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(i + 1).").monospacedDigit().foregroundStyle(Theme.secondaryText)
                            Text(step).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.callout)
            }
            if ask.kind == .access, let need = ask.need {
                Text(need)
                    .font(.callout.monospaced())
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
            }
            if let reply {
                answered(reply)
            } else if answerable {
                form
            }
            if let error {
                Text(error).font(.footnote).foregroundStyle(Theme.badText)
            }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !ask.options.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                    ForEach(ask.options) { option in
                        OptionButton(option: option, chosen: selected == option.id, anyChosen: selected != nil) {
                            selected = selected == option.id ? nil : option.id
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                TextField(ask.options.isEmpty ? "Reply to the agent…" : "Add a note…", text: $note, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                    .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.control, lineWidth: 1.5))
                    .disabled(sending)
                Button(action: send) {
                    if sending { ProgressView() } else { Text("Send").font(.headline) }
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .controlSize(.large)
                .disabled(!canSend)
            }
        }
    }

    private func answered(_ reply: HandbackReply) -> some View {
        let label = reply.optionId.flatMap { id in ask.options.first { $0.id == id }?.label }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark").font(.body.weight(.bold)).foregroundStyle(Theme.answeredText)
            VStack(alignment: .leading, spacing: 2) {
                if let label { Text(label).font(.headline).foregroundStyle(Theme.answeredText) }
                if let text = reply.text, !text.isEmpty { Text(text).font(.body) }
                Text(reply.deliveryLabel).font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.answeredBackground, in: RoundedRectangle(cornerRadius: 12))
    }

    private func send() {
        guard canSend else { return }
        sending = true
        error = nil
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                try await model.reply(to: handback, ask: ask, optionId: selected, text: text.isEmpty ? nil : text)
                note = ""
                selected = nil
            } catch {
                // Whatever was typed stays in the field to send again.
                self.error = error.localizedDescription
            }
            sending = false
        }
    }
}

struct OptionButton: View {
    let option: HandbackOption
    let chosen: Bool
    let anyChosen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                if option.recommended == true {
                    Text("agent's pick")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(chosen ? Color(.systemBackground).opacity(0.8) : Theme.accent)
                }
                Text(option.label).font(.headline)
                if let detail = option.detail {
                    Text(detail).font(.footnote).foregroundStyle(chosen ? Color(.systemBackground).opacity(0.8) : Theme.secondaryText)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .foregroundStyle(chosen ? Color(.systemBackground) : Color.primary)
            .background(background, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(border, lineWidth: chosen || showPick ? 2 : 1.5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    /// The agent's pick stands out until you choose something yourself.
    private var showPick: Bool { option.recommended == true && !anyChosen }
    private var background: Color { chosen ? Color.primary : (showPick ? Theme.accent.opacity(0.1) : Color(.systemBackground)) }
    private var border: Color { chosen ? Color.primary : (showPick ? Theme.accent : Theme.control) }
}
