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
                if handback.state == .superseded {
                    Text("Replaced by a newer handback from this agent.")
                        .font(.ui(.footnote))
                        .foregroundStyle(Theme.tertiaryText)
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
                    Text(handback.summary)
                        .font(.ui(.body))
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
                            Text(entry.purgedAt == nil ? "Open report: \(entry.title)" : "Report deleted to free space: \(entry.title)").font(.ui(.body).weight(.semibold)).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.ui(.footnote).weight(.semibold)).foregroundStyle(Theme.tertiaryText)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .frame(minHeight: 60)
                        .overlay(RoundedRectangle(cornerRadius: BlockStyle.radius).strokeBorder(BlockStyle.line))
                    }
                    .buttonStyle(.plain)
                }
                if !handback.did.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("What it did").font(.ui(.headline))
                        ForEach(handback.did, id: \.self) { line in
                            Label {
                                Text(line).fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: "checkmark").font(.ui(.footnote).weight(.bold)).foregroundStyle(BlockStyle.good)
                            }
                            .font(.ui(.subheadline))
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
                            .foregroundStyle(Theme.tertiaryText)
                        sendButton
                    }
                }
                if let sendError {
                    Text(sendError).font(.ui(.footnote)).foregroundStyle(Theme.badText)
                }
                if handback.needsYou {
                    quietAction("Answered it in the terminal, or nothing to say?", button: "Dismiss") { dismiss() }
                }
                HStack {
                    Spacer(minLength: 0)
                    Button(role: .destructive) { confirmingDelete = true } label: {
                        Text("Delete handback…")
                            .font(.ui(.subheadline))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                }
                if let deleteError {
                    Text(deleteError).font(.ui(.footnote)).foregroundStyle(Theme.badText)
                }
            }
            .padding(.horizontal, Platform.isMac ? 32 : 16)
            .padding(.top, Platform.isMac ? 16 : 4)
            .padding(.bottom, 32)
            .frame(maxWidth: Platform.isMac ? 784 : 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { contentFrame = $0 }
        .background(Color(.systemBackground))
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
            sketch = nil
        }
        .fullScreenCover(item: $sketchBase) { base in
            SketchEditor(base: base.image, action: "Attach", notePlaceholder: "Note for the agent (optional)") { sketch = $0 }
        }
        .fullScreenCover(item: $report) { entry in
            if let client = model.client { ArtifactView(entry: entry, client: client) }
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
                .foregroundStyle(Theme.secondaryText)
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
            .foregroundStyle(canSend ? Color(.systemBackground) : Theme.tertiaryText)
            .background(canSend ? Color.primary : BlockStyle.soft2, in: Capsule())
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
                .background(BlockStyle.soft)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(BlockStyle.line))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Drawing attached").font(.ui(.subheadline).weight(.semibold))
                Text(sketch.note.isEmpty ? "Goes with your answer when you send." : sketch.note)
                    .font(.ui(.footnote))
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Button("Remove") { self.sketch = nil }
                .buttonStyle(.bordered)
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
                    .foregroundStyle(agent?.hasPrefix("Codex") == true ? Color(.systemBackground) : .white)
                    .frame(width: 24, height: 24)
                    .background(agent?.hasPrefix("Codex") == true ? Color.primary : Color(light: 0xD97757, dark: 0xD97757), in: Circle())
                    .accessibilityHidden(true)
                if let agent { Text(agent).font(.ui(.subheadline).weight(.semibold)) }
                Text("\(handback.projectName) · \(handback.createdAt.shortAge)")
                    .font(.ui(.subheadline))
                    .foregroundStyle(Theme.tertiaryText)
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
                .font(.ui(.title2).bold())
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func quietAction(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(text)
                .font(.ui(.subheadline))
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
                Text(ask.question)
                    .font(.ui(.title3).weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if ask.kind == .access, let need = ask.need {
                Text(need)
                    .font(.ui(.callout).monospaced())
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
        .padding(.top, 6)
    }

    private var checklistView: some View {
        let done = shownMarks.compactMap { $0 }.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(ask.question).font(.ui(.headline))
                Spacer()
                Text("\(done) of \(ask.steps.count)").font(.ui(.footnote).monospacedDigit()).foregroundStyle(Theme.tertiaryText)
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
            ProgressView(value: Double(done), total: Double(max(1, ask.steps.count)))
                .tint(BlockStyle.good)
                .padding(.horizontal, 14).padding(.bottom, 4)
                .accessibilityHidden(true)
            ForEach(Array(ask.steps.enumerated()), id: \.offset) { i, step in
                if i > 0 { Divider().overlay(BlockStyle.soft2) }
                StepRow(number: i + 1, text: step, words: ask.stepWords, mark: shownMarks[safe: i] ?? nil, editable: answerable && !sending) { result in
                    guard draft.marks.indices.contains(i) else { return }
                    draft.marks[i] = draft.marks[i] == result ? nil : result
                }
            }
        }
        .padding(.bottom, 4)
        .background(BlockStyle.soft, in: RoundedRectangle(cornerRadius: BlockStyle.radius))
    }

    private var composer: some View {
        HStack(spacing: 8) {
            TextField(checklist ? ask.stepWords.note : options.isEmpty ? "Reply to the agent" : "Add a note (optional)", text: $draft.note, axis: .vertical)
                .lineLimit(1...4)
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
                .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(BlockStyle.line))
                .disabled(sending)
            if let sendButton { sendButton }
        }
    }

    private func answered(_ reply: HandbackReply) -> some View {
        let label = reply.optionId.flatMap { id in ask.options.first { $0.id == id }?.label }
        let broken = (reply.steps ?? []).enumerated().filter { $0.element == .broken }.map { String($0.offset + 1) }
        return VStack(alignment: .trailing, spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                if checklist, reply.steps != nil {
                    Text(broken.isEmpty ? ask.stepWords.allWorks : ask.stepWords.someBroken(broken.joined(separator: ", "))).font(.ui(.body).weight(.semibold))
                } else if let label {
                    Text(label).font(.ui(.body).weight(.semibold))
                }
                if let text = reply.text, !text.isEmpty { Text(text).font(.ui(.body)) }
                if let name = reply.sketch, let client = model.client { SketchThumbnail(url: client.sketchURL(name)) }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(BlockStyle.soft, in: RoundedRectangle(cornerRadius: 20))
            Text(reply.deliveryLabel).font(.ui(.footnote)).foregroundStyle(Theme.tertiaryText)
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
    let words: StepWords
    let mark: StepResult?
    let editable: Bool
    let set: (StepResult) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().strokeBorder(mark == nil ? Theme.control : .clear, lineWidth: 2)
                    .background(Circle().fill(mark == .works ? BlockStyle.good : mark == .broken ? BlockStyle.bad : .clear))
                if let mark {
                    Image(systemName: mark == .works ? "checkmark" : "xmark").font(.ui(.caption2).weight(.heavy)).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.ui(.caption).weight(.semibold)).foregroundStyle(Theme.tertiaryText)
                }
            }
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(text)
                    .font(.ui(.body))
                    .foregroundStyle(mark == .works ? Theme.tertiaryText : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if editable {
                    HStack(spacing: 8) {
                        pill(words.works, .works, BlockStyle.good)
                        pill(words.broken, .broken, BlockStyle.bad)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(number): \(text)\(mark.map { ", " + ($0 == .works ? words.works : words.broken).lowercased() } ?? "")")
    }

    private func pill(_ title: String, _ result: StepResult, _ tint: Color) -> some View {
        let on = mark == result
        return Button { set(result) } label: {
            Text(title)
                .font(.ui(.subheadline).weight(.semibold))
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
                            Text(option.label).font(.ui(.body).weight(.semibold))
                            if option.recommended == true { RecommendedTag() }
                        }
                        if let detail = option.detail {
                            Text(detail).font(.ui(.subheadline)).foregroundStyle(Theme.tertiaryText)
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
            if let m = option.media, handback.media?[safe: m]?.type == .image, !handback.isPurged(m), let client = model.client {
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
            Text(mark).font(.ui(.subheadline).weight(.bold)).foregroundStyle(tint).accessibilityLabel(mark == "+" ? "For" : "Against")
            Text(text).font(.ui(.subheadline)).foregroundStyle(Theme.tertiaryText)
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
