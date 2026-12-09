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
    @Environment(\.openURL) private var openURL
    @State private var cardHeight: CGFloat = 120
    @State private var cardLoaded = false
    @State private var cardError: String?
    @State private var viewing: ViewingMedia?
    @State private var drafts: [String: AskDraft] = [:]
    @State private var sending = false
    @State private var sendError: String?
    /// A drawing waiting to go with the answers, on the first question.
    @State private var sketch: Sketch?
    @State private var sketchBase: SketchBase?
    @State private var contentFrame: CGRect = .zero
    @State private var confirmingDelete = false
    @State private var deleteError: String?

    private var index: Int? { order.firstIndex { $0.id == handback.id } }
    private var images: [Int] { (handback.media ?? []).indices.filter { handback.media![$0].type == .image && !handback.isPurged($0) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Platform.isMac ? 24 : 20) {
                header
                if let error = model.error {
                    Label(error, systemImage: "wifi.exclamationmark")
                        .font(.ui(.subheadline))
                        .foregroundStyle(Studio.slate)
                }
                if handback.state == .superseded {
                    Text("Replaced by a newer handback from this agent.")
                        .font(.ui(.footnote))
                        .foregroundStyle(Studio.mute)
                }
                if handback.state == .dismissed {
                    quietAction(handback.setAside.note, button: "Back to Needs you") {
                        Task { await model.setDismissed(handback, false) }
                    }
                }
                if let client = model.client {
                    // The result itself leads: media no component shows in place.
                    if !handback.looseMedia.isEmpty {
                        MediaMosaic(handback: handback, client: client, indexes: handback.looseMedia, open: open)
                    }
                    LinkedText(handback.summary, base: client.base)
                        .font(.ui(.body))
                        .foregroundStyle(Studio.slate)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(Array((handback.blocks ?? []).enumerated()), id: \.offset) { _, block in
                        BlockView(block: block, handback: handback, client: client, open: open)
                    }
                    if handback.hasHtml == true {
                        CardWebView(url: client.cardURL(handback), reloadID: model.inboxReloadVersion,
                                    height: $cardHeight, loaded: $cardLoaded, loadError: $cardError)
                            .frame(height: cardHeight)
                            .overlay { if !cardLoaded { ProgressView() } }
                            .padding(12)
                            .overlay(RoundedRectangle(cornerRadius: Studio.radius).strokeBorder(Studio.line))
                            .accessibilityLabel("The agent's visual")
                        if let cardError {
                            Label(cardError, systemImage: "wifi.exclamationmark")
                                .font(.ui(.subheadline))
                                .foregroundStyle(Studio.slate)
                        }
                    }
                }
                if let entry = handback.visualEntry {
                    Button {
                        if let client = model.client { openURL(client.permalink(entry)) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.text")
                                .frame(width: 36, height: 36)
                                .background(Studio.wash, in: RoundedRectangle(cornerRadius: 10))
                                .accessibilityHidden(true)
                            Text(entry.purgedAt == nil ? "Open report: \(entry.title)" : "Report deleted to free space: \(entry.title)").font(.ui(.body).weight(.semibold)).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.ui(.footnote).weight(.semibold)).foregroundStyle(Studio.mute)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .frame(minHeight: 60)
                        .studioCard()
                    }
                    .buttonStyle(.plain)
                }
                if !handback.did.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle("What it did")
                        ForEach(handback.did, id: \.self) { line in
                            Label {
                                LinkedText(line, base: model.client?.base).fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: "checkmark").font(.ui(.footnote).weight(.bold)).foregroundStyle(Studio.green)
                            }
                            .font(.ui(.subheadline))
                            .foregroundStyle(Studio.ink)
                        }
                    }
                }
                ForEach(handback.links, id: \.url) { LinkCard(link: $0) }
                ForEach(handback.asks) { ask in
                    AskView(
                        handback: handback,
                        ask: ask,
                        reply: handback.reply(for: ask),
                        draft: draftBinding(ask),
                        sending: sending,
                        sendButton: pending.count == 1 ? AnyView(sendButton) : nil,
                        open: open
                    )
                }
                if let sketch { attachedSketch(sketch) }
                if pending.count > 1 {
                    HStack(spacing: 12) {
                        Spacer(minLength: 0)
                        Text(readyCount == pending.count ? "Ready to send" : "\(readyCount) of \(pending.count) answered")
                            .font(.ui(.subheadline))
                            .foregroundStyle(Studio.mute)
                        sendButton
                    }
                }
                if let sendError {
                    Text(sendError).font(.ui(.footnote)).foregroundStyle(Studio.bad)
                }
                if handback.needsYou {
                    quietAction("Answered it in the terminal, or nothing to say?", button: "Dismiss") { dismiss() }
                }
                HStack {
                    Spacer(minLength: 0)
                    Button(role: .destructive) { confirmingDelete = true } label: {
                        Text("Delete handback…")
                            .font(.ui(.subheadline).weight(.medium))
                            .foregroundStyle(Studio.bad)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                }
                if let deleteError {
                    Text(deleteError).font(.ui(.footnote)).foregroundStyle(Studio.bad)
                }
            }
            .padding(.horizontal, Platform.isMac ? 32 : 16)
            .padding(.top, Platform.isMac ? 16 : 4)
            .padding(.bottom, 32)
            .frame(maxWidth: Platform.isMac ? 784 : 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { contentFrame = $0 }
        .background(Studio.ground)
        .confirmationDialog("Delete this handback for good?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { delete() }
            Button("Keep", role: .cancel) {}
        } message: {
            Text(deleteMessage)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !Platform.isMac {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    pagerCount
                    pagerButtons
                }
                if !pending.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) { annotateButton }
                }
            }
        }
        .macHidesNavigationBar()
        .onChange(of: handback.id) {
            drafts = [:]
            sendError = nil
            cardError = nil
            sketch = nil
        }
        .fullScreenCover(item: $sketchBase) { base in
            SketchEditor(base: base.image, action: "Attach", notePlaceholder: "Note for the agent (optional)") { sketch = $0 }
        }
        .fullScreenCover(item: $viewing) { start in
            if let client = model.client {
                FullScreenImages(handback: handback, client: client, indexes: images, start: start.index, attach: pending.isEmpty ? nil : { sketch = $0 })
            }
        }
    }

    @ViewBuilder private var pagerCount: some View {
        if let index {
            Text("\(index + 1) of \(order.count)")
                .font(.ui(.subheadline).monospacedDigit())
                .foregroundStyle(Studio.slate)
                .lineLimit(1)
                .fixedSize()
                .padding(.trailing, 4)
        }
    }

    @ViewBuilder private var pagerButtons: some View {
        Button { step(-1) } label: { Image(systemName: "chevron.up") }
            .disabled((index ?? 0) <= 0)
            .accessibilityLabel("Previous handback")
        Button { step(1) } label: { Image(systemName: "chevron.down") }
            .disabled(index.map { $0 >= order.count - 1 } ?? true)
            .accessibilityLabel("Next handback")
    }

    /// Questions still waiting on an answer. They are sent together, so the
    /// agent is woken once with all of them instead of starting on the first.
    private var pending: [HandbackAsk] {
        handback.state == .superseded ? [] : handback.asks.filter { handback.reply(for: $0) == nil }
    }
    private func draft(_ ask: HandbackAsk) -> AskDraft { drafts[ask.id] ?? AskDraft(ask) }
    private func draftBinding(_ ask: HandbackAsk) -> Binding<AskDraft> {
        Binding(get: { draft(ask) }, set: { drafts[ask.id] = $0 })
    }
    /// The drawing answers the first question on its own, as a note would.
    private var readyCount: Int {
        pending.filter { draft($0).isReady(for: $0) || (sketch != nil && $0.id == pending.first?.id) }.count
    }
    private var canSend: Bool { !sending && !pending.isEmpty && readyCount == pending.count }

    private var sendButton: some View {
        let checklistOnly = pending.count == 1 && pending.first?.kind == .steps
        let label = checklistOnly ? "Send results" : pending.count > 1 ? "Send answers" : "Send"
        return Button(action: send) {
            Group {
                if sending { ProgressView() }
                else if pending.count > 1 || checklistOnly { Text(label).font(.ui(.body).weight(.semibold)).padding(.horizontal, 8) }
                else { Image(systemName: "arrow.up").font(.ui(.body).weight(.bold)) }
            }
            .frame(minWidth: 48, minHeight: 48)
            .foregroundStyle(canSend ? Studio.onFill : Studio.mute)
            .background(canSend ? Studio.fill : Studio.wash, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!canSend)
        .accessibilityLabel(label)
    }

    private func send() {
        guard canSend else { return }
        sending = true
        sendError = nil
        var answers = pending.map { draft($0).answer(for: $0) }
        if let sketch, !answers.isEmpty {
            answers[0]["sketch"] = sketch.base64
            if !sketch.note.isEmpty {
                answers[0]["text"] = [answers[0]["text"] as? String, sketch.note].compactMap { $0 }.joined(separator: "\n")
            }
        }
        Task {
            do {
                try await model.reply(to: handback, answers: answers)
                drafts = [:]
                sketch = nil
            } catch {
                // Whatever was typed and marked stays, to send again.
                sendError = error.localizedDescription
            }
            sending = false
        }
    }

    private var annotateButton: some View {
        Button {
            if let image = ScreenCapture.image(of: contentFrame) { sketchBase = SketchBase(image: image) }
        } label: {
            Image(systemName: "pencil.tip.crop.circle")
        }
        .accessibilityLabel("Draw on this for the agent")
    }

    private func attachedSketch(_ sketch: Sketch) -> some View {
        HStack(spacing: 12) {
            Image(uiImage: sketch.image)
                .resizable()
                .scaledToFit()
                .frame(width: 64, height: 64)
                .background(Studio.wash)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Studio.line))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Drawing attached").font(.ui(.subheadline).weight(.semibold))
                Text(sketch.note.isEmpty ? "Goes with your answer when you send." : sketch.note)
                    .font(.ui(.footnote))
                    .foregroundStyle(Studio.mute)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Button("Remove") { self.sketch = nil }
                .buttonStyle(.pill(.secondary))
                .disabled(sending)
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
                    .font(.ui(.caption).weight(.bold))
                    .foregroundStyle(agent?.hasPrefix("Codex") == true ? Studio.onFill : .white)
                    .frame(width: 24, height: 24)
                    .background(agent?.hasPrefix("Codex") == true ? Studio.fill : Self.claudeOrange, in: Circle())
                    .accessibilityHidden(true)
                if let agent { Text(agent).font(.ui(.subheadline).weight(.semibold)) }
                Text("\(handback.projectName) · \(handback.createdAt.shortAge)")
                    .font(.ui(.subheadline))
                    .foregroundStyle(Studio.mute)
                    .foregroundStyle(Studio.mute)
                    .lineLimit(1)
                StatusChip(status: handback.status, muted: !handback.needsYou)
                if Platform.isMac {
                    // The pager sits on the handback's own top line: a bar of
                    // its own under the window's tabs was a second header.
                    Spacer(minLength: 12)
                    HStack(spacing: 2) {
                        if !pending.isEmpty { annotateButton }
                        pagerCount
                        pagerButtons
                    }
                    .buttonStyle(.borderless)
                }
            }
            Text(handback.title)
                .font(.serif(.title))
                .foregroundStyle(Studio.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func quietAction(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(text)
                .font(.ui(.subheadline))
                .foregroundStyle(Studio.slate)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(button, action: action)
                .buttonStyle(.pill(.secondary))
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 10)
        .background(Studio.wash, in: RoundedRectangle(cornerRadius: Studio.radius))
    }

    private static let claudeOrange = Color(light: 0xD97757, dark: 0xD97757)

    /// Out of Needs you, on to the next thing waiting (back to the list if none).
    private func dismiss() {
        let next = order.first { $0.id != handback.id && $0.needsYou }
        Task {
            await model.setDismissed(handback, true)
            if let next { select(next.id) } else { close() }
        }
    }

    private var deleteMessage: String {
        let what = handback.visualEntry == nil ? "Its replies, screenshots and drawings" : "Its replies, screenshots, report and drawings"
        let waiting = handback.needsYou ? " The agent is still waiting and won't get an answer." : ""
        return "\(what) are removed from the Mac and can't be brought back.\(waiting)"
    }

    /// Like Dismiss, it moves on to the next handback, or back to the list.
    private func delete() {
        let next = index.flatMap { i in order.indices.contains(i + 1) ? order[i + 1] : i > 0 ? order[i - 1] : nil }
        Task {
            do {
                try await model.delete(handback)
                if let next { select(next.id) } else { close() }
            } catch {
                deleteError = error.localizedDescription
            }
        }
    }

    private func step(_ by: Int) {
        guard let index, order.indices.contains(index + by) else { return }
        select(order[index + by].id)
    }
}

/// What has been picked and typed for one question before Send.
struct AskDraft {
    var selected: String?
    var note = ""
    var marks: [StepResult?]

    init(_ ask: HandbackAsk) { marks = ask.steps.map { _ in nil } }

    private static let defaultStepIds: Set<String> = ["passed", "failed"]
    /// The default Passed/Failed are what the checklist itself answers.
    static func derived(_ ask: HandbackAsk) -> Bool {
        ask.kind == .steps && ask.options.allSatisfy { defaultStepIds.contains($0.id) }
    }

    func isReady(for ask: HandbackAsk) -> Bool {
        ask.kind == .steps
            ? marks.count == ask.steps.count && marks.allSatisfy { $0 != nil }
            : selected != nil || !note.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func answer(for ask: HandbackAsk) -> [String: Any] {
        var body: [String: Any] = ["askId": ask.id]
        let steps = ask.kind == .steps ? marks.compactMap { $0 } : nil
        let optionId = Self.derived(ask) ? (steps?.contains(.broken) == true ? "failed" : "passed") : selected
        if let optionId, ask.options.contains(where: { $0.id == optionId }) { body["optionId"] = optionId }
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { body["text"] = text }
        if let steps { body["steps"] = steps.map(\.rawValue) }
        return body
    }
}

/// One question: options as cards, a steps ask as a checklist marked Works or
/// Broken per step (Done or Stuck for a to-do). Picking only selects, so a note can go with it; the
/// handback's one Send answers every question. Once answered, your answer
/// shows as your own bubble.
struct AskView: View {
    let handback: Handback
    let ask: HandbackAsk
    let reply: HandbackReply?
    @Binding var draft: AskDraft
    let sending: Bool
    /// Beside the note when this is the only question left.
    let sendButton: AnyView?
    let open: (Int) -> Void
    @Environment(AppModel.self) private var model

    private var answerable: Bool { handback.state != .superseded && reply == nil }
    private var checklist: Bool { ask.kind == .steps }
    private var options: [HandbackOption] { ask.kind == .text || AskDraft.derived(ask) ? [] : ask.options }
    private var shownMarks: [StepResult?] { reply?.steps.map { $0.map(Optional.some) } ?? draft.marks }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !checklist {
                LinkedText(ask.question, base: model.client?.base)
                    .font(.serif(.title2))
                    .foregroundStyle(Studio.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 2)
            }
            if ask.kind == .access, let need = ask.need {
                LinkedText(need, base: model.client?.base)
                    .font(.ui(.callout).monospaced())
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Studio.wash, in: RoundedRectangle(cornerRadius: 12))
            }
            if checklist { checklistView }
            if !options.isEmpty {
                VStack(spacing: 8) {
                    ForEach(options) { option in
                        OptionCard(
                            handback: handback,
                            option: option,
                            chosen: (reply?.optionId ?? draft.selected) == option.id,
                            enabled: answerable && !sending,
                            pick: { draft.selected = draft.selected == option.id ? nil : option.id },
                            open: open
                        )
                    }
                }
            }
            if answerable { composer }
            if let reply { answered(reply) }
        }
        .padding(checklist ? 0 : 16)
        .padding(.bottom, checklist && answerable ? 16 : 0)
        .background(answerable ? Studio.raised : .clear, in: RoundedRectangle(cornerRadius: 24))
        .overlay { if answerable { RoundedRectangle(cornerRadius: 24).strokeBorder(Studio.line) } }
        .shadow(color: .black.opacity(answerable ? 0.06 : 0), radius: 14, y: 6)
        .padding(.top, 6)
    }

    private var checklistView: some View {
        let done = shownMarks.compactMap { $0 }.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                LinkedText(ask.question, base: model.client?.base).font(.serif(.title2)).foregroundStyle(Studio.ink)
                Spacer()
                Text("\(done) of \(ask.steps.count)").font(.ui(.footnote).monospacedDigit()).foregroundStyle(Studio.mute)
            }
            .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 8)
            ForEach(Array(ask.steps.enumerated()), id: \.offset) { i, step in
                Rectangle().fill(Studio.line).frame(height: 1)
                StepRow(number: i + 1, text: step, base: model.client?.base, words: ask.stepWords, mark: shownMarks[safe: i] ?? nil, editable: answerable && !sending) { result in
                    guard draft.marks.indices.contains(i) else { return }
                    draft.marks[i] = draft.marks[i] == result ? nil : result
                }
            }
        }
        .background(answerable ? .clear : Studio.surface, in: RoundedRectangle(cornerRadius: 24))
        .overlay { if !answerable { RoundedRectangle(cornerRadius: 24).strokeBorder(Studio.line) } }
    }

    private var composer: some View {
        HStack(spacing: 8) {
            TextField(checklist ? ask.stepWords.note : options.isEmpty ? "Reply to the agent" : "Add a note (optional)", text: $draft.note, axis: .vertical)
                .lineLimit(1...4)
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
                .background(Studio.surface, in: RoundedRectangle(cornerRadius: 24))
                .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Studio.line))
                .disabled(sending)
            if let sendButton { sendButton }
        }
        .padding(.horizontal, checklist ? 16 : 0)
        .padding(.top, checklist ? 4 : 2)
    }

    private func answered(_ reply: HandbackReply) -> some View {
        let label = reply.optionId.flatMap { id in ask.options.first { $0.id == id }?.label }
        let broken = (reply.steps ?? []).enumerated().filter { $0.element == .broken }.map { String($0.offset + 1) }
        return VStack(alignment: .trailing, spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                Text(label == nil && !checklist ? "You wrote" : "You chose").font(.ui(.footnote, design: .serif)).italic().opacity(0.75)
                if checklist, reply.steps != nil {
                    Text(broken.isEmpty ? ask.stepWords.allWorks : ask.stepWords.someBroken(broken.joined(separator: ", "))).font(.ui(.body).weight(.semibold))
                } else if let label {
                    Text(label).font(.ui(.body).weight(.semibold))
                }
                if let text = reply.text, !text.isEmpty { LinkedText(text, base: model.client?.base).font(.ui(.body)) }
                if let name = reply.sketch, let client = model.client { SketchThumbnail(url: client.sketchURL(name)) }
            }
            .foregroundStyle(Studio.onFill)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Studio.fill, in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 6, topTrailingRadius: 18))
            Label(reply.deliveryLabel, systemImage: "checkmark").font(.ui(.footnote)).foregroundStyle(Studio.green)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 48)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You answered")
    }
}

struct StepRow: View {
    let number: Int
    let text: String
    let base: URL?
    let words: StepWords
    let mark: StepResult?
    let editable: Bool
    let set: (StepResult) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Group {
                if let mark {
                    Image(systemName: mark == .works ? "checkmark" : "xmark")
                        .font(.ui(.subheadline).weight(.bold))
                        .foregroundStyle(mark == .works ? Studio.green : Studio.bad)
                } else {
                    Text("\(number)").font(.serif(.title2)).foregroundStyle(Studio.mute)
                }
            }
            .frame(width: 20, alignment: .leading)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                LinkedText(text, base: base)
                    .font(.ui(.body))
                    .foregroundStyle(mark == .works ? Studio.mute : Studio.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if editable {
                    HStack(spacing: 8) {
                        pill(words.works, .works, "checkmark", Studio.green, Studio.greenBg)
                        pill(words.broken, .broken, "xmark", Studio.bad, Studio.badBg)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(number): \(text)\(mark.map { ", " + ($0 == .works ? words.works : words.broken).lowercased() } ?? "")")
    }

    private func pill(_ title: String, _ result: StepResult, _ icon: String, _ tint: Color, _ tintBg: Color) -> some View {
        let on = mark == result
        return Button { set(result) } label: {
            Label(title, systemImage: icon)
                .font(.ui(.subheadline).weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 38)
                .foregroundStyle(on ? tint : Studio.ink)
                .background(on ? tintBg : Studio.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(on ? tint : Studio.line, lineWidth: on ? 1.5 : 1))
                .contentShape(Capsule())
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
            if let m = option.media, handback.media?[safe: m]?.type == .image, !handback.isPurged(m), let client = model.client {
                Button { open(m) } label: {
                    AsyncImage(url: client.mediaURL(handback, m)) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() } else { Studio.wash }
                    }
                    .frame(width: 88)
                    .frame(maxHeight: .infinity)
                    .clipped()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open image for \(option.label)")
            }
            Button(action: pick) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(option.label).font(.ui(.body).weight(.semibold)).foregroundStyle(Studio.ink)
                        if option.recommended == true { RecommendedTag() }
                        if let detail = option.detail {
                            LinkedText(detail, base: model.client?.base).font(.ui(.subheadline)).foregroundStyle(Studio.slate)
                        }
                        ForEach(option.pros ?? [], id: \.self) { reason("+", $0, Studio.green) }
                        ForEach(option.cons ?? [], id: \.self) { reason("−", $0, Studio.mute) }
                    }
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    ZStack {
                        if chosen {
                            Circle().fill(Studio.fill)
                            Image(systemName: "checkmark").font(.ui(.caption).weight(.bold)).foregroundStyle(Studio.onFill)
                        } else {
                            Circle().strokeBorder(Studio.control, lineWidth: 1.5)
                        }
                    }
                    .frame(width: 22, height: 22)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .accessibilityAddTraits(chosen ? .isSelected : [])
        }
        .background(Studio.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(chosen ? Studio.ink : Studio.line, lineWidth: chosen ? 1.5 : 1))
        .opacity(!enabled && !chosen ? 0.55 : 1)
    }

    private func reason(_ mark: String, _ text: String, _ tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(mark).font(.ui(.subheadline).weight(.bold)).foregroundStyle(tint).accessibilityLabel(mark == "+" ? "For" : "Against")
            LinkedText(text, base: model.client?.base).font(.ui(.subheadline)).foregroundStyle(mark == "+" ? Studio.green : Studio.mute)
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
