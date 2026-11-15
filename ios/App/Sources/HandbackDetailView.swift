import SwiftUI

/// One handback, read like a chat reply: who sent it, the title, its
/// screenshots and components, the question as cards or a checklist, and your
/// answer as your own bubble. Up and down step through the list.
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
    @State private var viewing: ViewingMedia?

    private var index: Int? { order.firstIndex { $0.id == handback.id } }
    private var images: [Int] { (handback.media ?? []).indices.filter { handback.media![$0].type == .image } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if handback.state == .superseded {
                    Text("Replaced by a newer handback from this agent.")
                        .font(.footnote)
                        .foregroundStyle(Theme.tertiaryText)
                }
                if handback.state == .dismissed {
                    quietAction("You dismissed this. The agent wasn't told; you can still answer it.", button: "Back to Needs you") {
                        Task { await model.setDismissed(handback, false) }
                    }
                }
                if let client = model.client {
                    // The result itself leads: media no component shows in place.
                    if !handback.looseMedia.isEmpty {
                        MediaMosaic(handback: handback, client: client, indexes: handback.looseMedia, open: open)
                    }
                    Text(handback.summary)
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(Array((handback.blocks ?? []).enumerated()), id: \.offset) { _, block in
                        BlockView(block: block, handback: handback, client: client, open: open)
                    }
                    if handback.hasHtml == true {
                        CardWebView(url: client.cardURL(handback), height: $cardHeight, loaded: $cardLoaded)
                            .frame(height: cardHeight)
                            .opacity(cardLoaded ? 1 : 0)
                            .overlay { if !cardLoaded { ProgressView() } }
                            .padding(12)
                            .overlay(RoundedRectangle(cornerRadius: BlockStyle.radius).strokeBorder(BlockStyle.line))
                            .accessibilityLabel("The agent's visual")
                    }
                }
                if let entry = handback.visualEntry {
                    Button { report = entry } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.text")
                                .frame(width: 36, height: 36)
                                .background(BlockStyle.soft, in: RoundedRectangle(cornerRadius: 10))
                            Text("Open report: \(entry.title)").font(.body.weight(.semibold)).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.tertiaryText)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .frame(minHeight: 60)
                        .overlay(RoundedRectangle(cornerRadius: BlockStyle.radius).strokeBorder(BlockStyle.line))
                    }
                    .buttonStyle(.plain)
                }
                if !handback.did.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("What it did").font(.headline)
                        ForEach(handback.did, id: \.self) { line in
                            Label {
                                Text(line).fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(BlockStyle.good)
                            }
                            .font(.subheadline)
                        }
                    }
                }
                ForEach(handback.links, id: \.url) { LinkCard(link: $0) }
                ForEach(handback.asks) { ask in
                    AskView(handback: handback, ask: ask, reply: handback.reply(for: ask), open: open)
                }
                if handback.needsYou {
                    quietAction("Answered it in the terminal, or nothing to say?", button: "Dismiss") { dismiss() }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 32)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let index {
                    Text("\(index + 1) of \(order.count)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .fixedSize()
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
        .fullScreenCover(item: $viewing) { start in
            if let client = model.client {
                FullScreenImages(handback: handback, client: client, indexes: images, start: start.index)
            }
        }
    }

    private func open(_ i: Int) {
        if handback.media?[safe: i]?.type == .image { viewing = ViewingMedia(index: i) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                let agent = AgentName.display(handback.agent)
                Text(String((agent ?? handback.projectName).prefix(1)).uppercased())
                    .font(.caption.weight(.bold))
                    .foregroundStyle(agent?.hasPrefix("Codex") == true ? Color(.systemBackground) : .white)
                    .frame(width: 24, height: 24)
                    .background(agent?.hasPrefix("Codex") == true ? Color.primary : Color(light: 0xD97757, dark: 0xD97757), in: Circle())
                    .accessibilityHidden(true)
                if let agent { Text(agent).font(.subheadline.weight(.semibold)) }
                Text("\(handback.projectName) · \(handback.createdAt.shortAge)")
                    .font(.subheadline)
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(1)
                StatusChip(status: handback.status, muted: !handback.needsYou)
            }
            Text(handback.title)
                .font(.title2.bold())
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func quietAction(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(button, action: action)
                .buttonStyle(.bordered)
                .controlSize(.large)
        }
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

/// One question: options as cards, a steps ask as a checklist marked Works or
/// Broken per step. Picking only selects, so a note can go with it; Send
/// answers. Once answered, your answer shows as your own bubble.
struct AskView: View {
    let handback: Handback
    let ask: HandbackAsk
    let reply: HandbackReply?
    let open: (Int) -> Void
    @Environment(AppModel.self) private var model
    @State private var selected: String?
    @State private var marks: [StepResult?] = []
    @State private var note = ""
    @State private var sending = false
    @State private var error: String?

    private static let defaultStepIds: Set<String> = ["passed", "failed"]
    private var answerable: Bool { handback.state != .superseded && reply == nil }
    private var checklist: Bool { ask.kind == .steps }
    /// The default Passed/Failed are what the checklist itself answers.
    private var derived: Bool { checklist && ask.options.allSatisfy { Self.defaultStepIds.contains($0.id) } }
    private var options: [HandbackOption] { ask.kind == .text || derived ? [] : ask.options }
    private var shownMarks: [StepResult?] { reply?.steps.map { $0.map(Optional.some) } ?? marks }
    private var allMarked: Bool { marks.count == ask.steps.count && marks.allSatisfy { $0 != nil } }
    private var canSend: Bool {
        guard !sending else { return false }
        return checklist ? allMarked : selected != nil || !note.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !checklist {
                Text(ask.question)
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if ask.kind == .access, let need = ask.need {
                Text(need)
                    .font(.callout.monospaced())
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(BlockStyle.soft, in: RoundedRectangle(cornerRadius: 12))
            }
            if checklist { checklistView }
            if !options.isEmpty {
                VStack(spacing: 8) {
                    ForEach(options) { option in
                        OptionCard(
                            handback: handback,
                            option: option,
                            chosen: (reply?.optionId ?? selected) == option.id,
                            enabled: answerable && !sending,
                            pick: { selected = selected == option.id ? nil : option.id },
                            open: open
                        )
                    }
                }
            }
            if answerable { composer }
            if let reply { answered(reply) }
            if let error {
                Text(error).font(.footnote).foregroundStyle(Theme.badText)
            }
        }
        .padding(.top, 6)
        .onAppear { if marks.count != ask.steps.count { marks = ask.steps.map { _ in nil } } }
    }

    private var checklistView: some View {
        let done = shownMarks.compactMap { $0 }.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(ask.question).font(.headline)
                Spacer()
                Text("\(done) of \(ask.steps.count)").font(.footnote.monospacedDigit()).foregroundStyle(Theme.tertiaryText)
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
            ProgressView(value: Double(done), total: Double(max(1, ask.steps.count)))
                .tint(BlockStyle.good)
                .padding(.horizontal, 14).padding(.bottom, 4)
                .accessibilityHidden(true)
            ForEach(Array(ask.steps.enumerated()), id: \.offset) { i, step in
                if i > 0 { Divider().overlay(BlockStyle.soft2) }
                StepRow(number: i + 1, text: step, mark: shownMarks[safe: i] ?? nil, editable: answerable && !sending) { result in
                    guard marks.indices.contains(i) else { return }
                    marks[i] = marks[i] == result ? nil : result
                }
            }
        }
        .padding(.bottom, 4)
        .background(BlockStyle.soft, in: RoundedRectangle(cornerRadius: BlockStyle.radius))
    }

    private var composer: some View {
        HStack(spacing: 8) {
            TextField(checklist ? "What broke? (optional)" : options.isEmpty ? "Reply to the agent" : "Add a note (optional)", text: $note, axis: .vertical)
                .lineLimit(1...4)
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
                .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(BlockStyle.line))
                .disabled(sending)
            Button(action: send) {
                Group {
                    if sending { ProgressView() }
                    else if checklist { Text("Send results").font(.body.weight(.semibold)).padding(.horizontal, 8) }
                    else { Image(systemName: "arrow.up").font(.body.weight(.bold)) }
                }
                .frame(minWidth: 48, minHeight: 48)
                .foregroundStyle(canSend ? Color(.systemBackground) : Theme.tertiaryText)
                .background(canSend ? Color.primary : BlockStyle.soft2, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel(checklist ? "Send results" : "Send")
        }
    }

    private func answered(_ reply: HandbackReply) -> some View {
        let label = reply.optionId.flatMap { id in ask.options.first { $0.id == id }?.label }
        let broken = (reply.steps ?? []).enumerated().filter { $0.element == .broken }.map { String($0.offset + 1) }
        return VStack(alignment: .trailing, spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                if checklist, reply.steps != nil {
                    Text(broken.isEmpty ? "Everything works" : "Step \(broken.joined(separator: ", ")) broken").font(.body.weight(.semibold))
                } else if let label {
                    Text(label).font(.body.weight(.semibold))
                }
                if let text = reply.text, !text.isEmpty { Text(text).font(.body) }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(BlockStyle.soft, in: RoundedRectangle(cornerRadius: 20))
            Text(reply.deliveryLabel).font(.footnote).foregroundStyle(Theme.tertiaryText)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 48)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You answered")
    }

    private func send() {
        guard canSend else { return }
        sending = true
        error = nil
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let steps = checklist ? marks.compactMap { $0 } : nil
        let optionId: String? = derived
            ? (steps?.contains(.broken) == true ? "failed" : "passed")
            : selected
        let valid = optionId.flatMap { id in ask.options.contains { $0.id == id } ? id : nil }
        Task {
            do {
                try await model.reply(to: handback, ask: ask, optionId: valid, text: text.isEmpty ? nil : text, steps: steps)
                note = ""
                selected = nil
            } catch {
                // Whatever was typed and marked stays, to send again.
                self.error = error.localizedDescription
            }
            sending = false
        }
    }
}

struct StepRow: View {
    let number: Int
    let text: String
    let mark: StepResult?
    let editable: Bool
    let set: (StepResult) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().strokeBorder(mark == nil ? Theme.control : .clear, lineWidth: 2)
                    .background(Circle().fill(mark == .works ? BlockStyle.good : mark == .broken ? BlockStyle.bad : .clear))
                if let mark {
                    Image(systemName: mark == .works ? "checkmark" : "xmark").font(.caption2.weight(.heavy)).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.caption.weight(.semibold)).foregroundStyle(Theme.tertiaryText)
                }
            }
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(text)
                    .font(.body)
                    .foregroundStyle(mark == .works ? Theme.tertiaryText : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if editable {
                    HStack(spacing: 8) {
                        pill("Works", .works, BlockStyle.good)
                        pill("Broken", .broken, BlockStyle.bad)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(number): \(text)\(mark.map { $0 == .works ? ", works" : ", broken" } ?? "")")
    }

    private func pill(_ title: String, _ result: StepResult, _ tint: Color) -> some View {
        let on = mark == result
        return Button { set(result) } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .foregroundStyle(on ? .white : Color.primary)
                .background(on ? tint : Color(.systemBackground), in: Capsule())
                .overlay(Capsule().strokeBorder(on ? .clear : BlockStyle.line))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), step \(number)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct OptionCard: View {
    let handback: Handback
    let option: HandbackOption
    let chosen: Bool
    let enabled: Bool
    let pick: () -> Void
    let open: (Int) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Button(action: pick) {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        Circle().strokeBorder(chosen ? Color.primary : Theme.control, lineWidth: 2)
                        if chosen {
                            Circle().fill(Color.primary)
                            Circle().fill(Color(.systemBackground)).frame(width: 8, height: 8)
                        }
                    }
                    .frame(width: 22, height: 22)
                    .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(option.label).font(.body.weight(.semibold))
                            if option.recommended == true { RecommendedTag() }
                        }
                        if let detail = option.detail {
                            Text(detail).font(.subheadline).foregroundStyle(Theme.tertiaryText)
                        }
                        ForEach(option.pros ?? [], id: \.self) { reason("+", $0, BlockStyle.good) }
                        ForEach(option.cons ?? [], id: \.self) { reason("−", $0, BlockStyle.bad) }
                    }
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            if let m = option.media, handback.media?[safe: m]?.type == .image, let client = model.client {
                Button { open(m) } label: {
                    AsyncImage(url: client.mediaURL(handback, m)) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() } else { BlockStyle.soft2 }
                    }
                    .frame(width: 96)
                    .frame(maxHeight: .infinity)
                    .clipped()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open image for \(option.label)")
            }
        }
        .background(chosen ? Color(.systemBackground) : BlockStyle.soft)
        .clipShape(RoundedRectangle(cornerRadius: BlockStyle.radius))
        .overlay(RoundedRectangle(cornerRadius: BlockStyle.radius).strokeBorder(chosen ? Color.primary : .clear, lineWidth: 2))
        .opacity(!enabled && !chosen ? 0.55 : 1)
    }

    private func reason(_ mark: String, _ text: String, _ tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(mark).font(.subheadline.weight(.bold)).foregroundStyle(tint).accessibilityLabel(mark == "+" ? "For" : "Against")
            Text(text).font(.subheadline).foregroundStyle(Theme.tertiaryText)
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
