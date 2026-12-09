import AVKit
import SwiftUI

/// A markdown artifact drawn natively, close to what the web viewer shows:
/// frontmatter as a panel, headings, paragraphs, nested lists, quotes, code,
/// tables and images or videos from the bundle. Apple's own parser does the
/// markdown; this only lays out the blocks it reports.
struct MarkdownDocument {
    struct Field: Hashable { let key: String; let value: String }

    struct Block: Identifiable {
        enum Kind {
            case heading(Int, AttributedString)
            case paragraph(AttributedString, marker: String?)
            case code(String, language: String?)
            case media(URL, alt: String)
            case table(header: [AttributedString], rows: [[AttributedString]])
            case rule
        }
        let id: Int
        let kind: Kind
        var depth = 0
        var quote = 0
        /// A list item after the first in its list: drawn closer to the one above.
        var tight = false
    }

    let fields: [Field]
    let blocks: [Block]

    /// `base` is the entry file's URL, so relative images and links resolve inside the bundle.
    init(source: String, base: URL) {
        let (fields, body) = Self.frontmatter(source)
        self.fields = fields
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        let parsed = (try? AttributedString(markdown: Self.keepLineBreaks(body), options: options, baseURL: base)) ?? AttributedString(body)
        blocks = Self.blocks(parsed)
    }

    // MARK: Parsing

    private static func blocks(_ parsed: AttributedString) -> [Block] {
        var blocks: [Block] = []
        var seenItems = Set<Int>()
        var table: (id: Int, header: [AttributedString], rows: [[AttributedString]], depth: Int, quote: Int)?
        func add(_ kind: Block.Kind, depth: Int = 0, quote: Int = 0, tight: Bool = false) {
            blocks.append(Block(id: blocks.count, kind: kind, depth: depth, quote: quote, tight: tight))
        }
        func flushTable() {
            if let t = table { add(.table(header: t.header, rows: t.rows), depth: t.depth, quote: t.quote) }
            table = nil
        }

        for (intent, range) in parsed.runs[\.presentationIntent] {
            let content = AttributedString(parsed[range])
            guard let components = intent?.components, let innermost = components.first else {
                flushTable()
                if !content.characters.allSatisfy(\.isWhitespace) { add(.paragraph(content, marker: nil)) }
                continue
            }
            let quote = components.filter { if case .blockQuote = $0.kind { true } else { false } }.count
            let lists = components.filter {
                switch $0.kind { case .orderedList, .unorderedList: true; default: false }
            }.count

            if let tableComponent = components.first(where: { if case .table = $0.kind { true } else { false } }) {
                if table?.id != tableComponent.identity { flushTable(); table = (tableComponent.identity, [], [], lists, quote) }
                var isHeader = false
                var row = 0
                for c in components {
                    if case .tableHeaderRow = c.kind { isHeader = true }
                    if case .tableRow(let index) = c.kind { row = index }
                }
                if isHeader { table?.header.append(content) } else {
                    while (table?.rows.count ?? 0) < row { table?.rows.append([]) }
                    table?.rows[row - 1].append(content)
                }
                continue
            }
            flushTable()

            var marker: String?
            var tight = false
            if let itemIndex = components.firstIndex(where: { if case .listItem = $0.kind { true } else { false } }),
               case .listItem(let ordinal) = components[itemIndex].kind {
                let item = components[itemIndex].identity
                if !seenItems.contains(item) {
                    seenItems.insert(item)
                    let ordered = components.dropFirst(itemIndex + 1).first.map { if case .orderedList = $0.kind { true } else { false } } ?? false
                    marker = ordered ? "\(ordinal)." : (lists > 1 ? "◦" : "•")
                    tight = ordinal > 1 || lists > 1
                }
            }

            switch innermost.kind {
            case .header(let level):
                add(.heading(level, content), depth: lists, quote: quote)
            case .codeBlock(let language):
                var code = String(content.characters)
                while code.hasSuffix("\n") { code.removeLast() }
                add(.code(code, language: language), depth: lists, quote: quote)
            case .thematicBreak:
                add(.rule, quote: quote)
            default:
                var text = AttributedString()
                var marker = marker
                func flushText() {
                    guard !text.characters.allSatisfy(\.isWhitespace) else { text = AttributedString(); return }
                    add(.paragraph(text, marker: marker), depth: lists, quote: quote, tight: tight)
                    marker = nil
                    text = AttributedString()
                }
                for (image, imageRange) in content.runs[\.imageURL] {
                    if let image {
                        flushText()
                        add(.media(image.absoluteURL, alt: String(content[imageRange].characters)), depth: lists, quote: quote)
                    } else {
                        text.append(content[imageRange])
                    }
                }
                flushText()
            }
        }
        flushTable()
        return blocks
    }

    /// The viewer renders single newlines as line breaks (remark-breaks), since
    /// agents often write lines without blank lines between them. Markdown would
    /// join them into one line, so each one becomes a hard break, outside code.
    private static func keepLineBreaks(_ source: String) -> String {
        var lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var fenced = false
        for i in lines.indices {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { fenced.toggle(); continue }
            guard !fenced, !trimmed.isEmpty, i + 1 < lines.count else { continue }
            let next = lines[i + 1].trimmingCharacters(in: .whitespaces)
            if next.isEmpty || next.hasPrefix("```") || next.hasPrefix("~~~") || trimmed.hasPrefix("|") || trimmed.hasPrefix("#") { continue }
            lines[i] += "  "
        }
        return lines.joined(separator: "\n")
    }

    /// Top-level `key: value` lines (and `- item` lists under a key) between
    /// leading --- fences, as the viewer's metadata panel shows them.
    private static func frontmatter(_ source: String) -> ([Field], String) {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let close = lines.dropFirst().firstIndex(where: { ["---", "..."].contains($0.trimmingCharacters(in: .whitespaces)) })
        else { return ([], source) }
        var fields: [Field] = []
        var listKey: String?
        var listItems: [String] = []
        func flushList() {
            if let key = listKey, !listItems.isEmpty { fields.append(Field(key: key, value: listItems.joined(separator: ", "))) }
            listKey = nil
            listItems = []
        }
        for line in lines[1..<close] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- "), listKey != nil {
                listItems.append(unquote(String(trimmed.dropFirst(2))))
                continue
            }
            guard !line.hasPrefix(" "), let colon = line.firstIndex(of: ":") else { continue }
            flushList()
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if value.isEmpty { listKey = key } else { fields.append(Field(key: key, value: unquote(value))) }
        }
        flushList()
        guard !fields.isEmpty else { return ([], source) }
        return (fields, lines[(close + 1)...].joined(separator: "\n"))
    }

    private static func unquote(_ value: String) -> String {
        var v = value
        if v.hasPrefix("[") && v.hasSuffix("]") { v = String(v.dropFirst().dropLast()) }
        if v.count >= 2, let f = v.first, f == v.last, f == "\"" || f == "'" { v = String(v.dropFirst().dropLast()) }
        return v
    }
}

struct MarkdownView: View {
    let document: MarkdownDocument

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if !document.fields.isEmpty { frontmatter.padding(.bottom, 16) }
            ForEach(document.blocks) { block in
                content(block)
                    .padding(.leading, CGFloat(max(0, block.depth - 1)) * 22)
                    .padding(.leading, block.quote > 0 ? 14 : 0)
                    .overlay(alignment: .leading) {
                        if block.quote > 0 { Capsule().fill(Studio.line).frame(width: 3) }
                    }
                    .padding(.top, topSpacing(block))
            }
        }
        .textSelection(.enabled)
    }

    private func topSpacing(_ block: MarkdownDocument.Block) -> CGFloat {
        if block.id == 0 { return 0 }
        if case .heading(let level, _) = block.kind { return level <= 2 ? 26 : 20 }
        return block.tight ? 6 : 12
    }

    @ViewBuilder private func content(_ block: MarkdownDocument.Block) -> some View {
        switch block.kind {
        case .heading(let level, let text):
            Text(text)
                .font(headingFont(level))
                .foregroundStyle(Studio.ink)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text, let marker):
            if let marker {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(marker).monospacedDigit().foregroundStyle(Studio.mute).frame(minWidth: 16, alignment: .trailing)
                    Text(text).foregroundStyle(Studio.ink).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if block.quote > 0 {
                Text(text).font(.ui(.body, design: .serif)).italic().foregroundStyle(Studio.slate)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(text).font(.ui(.body, design: .serif)).lineSpacing(4).foregroundStyle(Studio.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, block.depth > 0 ? 24 : 0)
            }
        case .code(let code, let language):
            VStack(alignment: .leading, spacing: 6) {
                if let language, !language.isEmpty {
                    Text(language).font(.ui(.caption).weight(.semibold)).foregroundStyle(Studio.mute)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code).font(.ui(.footnote, design: .monospaced)).foregroundStyle(Studio.ink).fixedSize()
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Studio.wash, in: RoundedRectangle(cornerRadius: 12))
        case .media(let url, let alt):
            MarkdownMedia(url: url, alt: alt)
        case .table(let header, let rows):
            MarkdownTable(header: header, rows: rows)
        case .rule:
            Studio.line.frame(height: 1)
        }
    }

    private var frontmatter: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(document.fields, id: \.self) { field in
                GridRow {
                    Text(field.key).font(.ui(.footnote).weight(.semibold)).foregroundStyle(Studio.mute)
                    Text(field.value).font(.ui(.footnote)).foregroundStyle(Studio.slate)
                }
            }
        }
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Studio.line.frame(height: 1) }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .serif(.largeTitle)
        case 2: .serif(.title2)
        case 3: .serif(.title3)
        default: .ui(.headline)
        }
    }
}

/// A table that fits its columns to the width and wraps the cells, as the
/// viewer does. Only a table too wide even with every column down to its
/// longest word scrolls sideways, with a shadow on each side that has more.
/// It used to sit unwrapped in a scroll view with the indicators hidden, so
/// the last column ran off the edge with nothing to say it was there.
private struct MarkdownTable: View {
    let header: [AttributedString]
    let rows: [[AttributedString]]
    @State private var width: CGFloat = 0
    @State private var more = MoreEdges()
    @Environment(\.colorScheme) private var colorScheme

    private static let inset: CGFloat = 12

    private struct MoreEdges: Equatable {
        var leading = false
        var trailing = false
    }

    private var columns: Int { max(header.count, rows.map(\.count).max() ?? 0) }

    var body: some View {
        ScrollView(.horizontal) {
            TableLayout(columns: columns, fitWidth: width - Self.inset * 2) {
                if !header.isEmpty {
                    ForEach(0..<columns, id: \.self) { cell(header, $0, bold: true) }
                }
                ForEach(rows.indices, id: \.self) { r in
                    if r > 0 || !header.isEmpty {
                        Studio.line.frame(height: 1).layoutValue(key: TableRule.self, value: true)
                    }
                    ForEach(0..<columns, id: \.self) { cell(rows[r], $0, bold: false) }
                }
            }
            .padding(Self.inset)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollIndicatorsFlash(onAppear: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onScrollGeometryChange(for: MoreEdges.self) { geometry in
            MoreEdges(
                leading: geometry.contentOffset.x > 1,
                trailing: geometry.contentOffset.x + geometry.containerSize.width < geometry.contentSize.width - 1
            )
        } action: { _, edges in
            more = edges
        }
        .overlay(alignment: .leading) { edgeShadow(from: .leading).opacity(more.leading ? 1 : 0) }
        .overlay(alignment: .trailing) { edgeShadow(from: .trailing).opacity(more.trailing ? 1 : 0) }
        .animation(.easeOut(duration: 0.15), value: more)
        .background(Studio.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Studio.line))
    }

    private func cell(_ row: [AttributedString], _ column: Int, bold: Bool) -> some View {
        let text = column < row.count ? row[column] : AttributedString()
        return Text(text)
            .font(bold ? .ui(.subheadline).weight(.semibold) : .ui(.subheadline))
            .layoutValue(key: LongestWord.self, value: Self.longestWord(text, bold: bold))
    }

    /// The narrowest a column can get without breaking a word. Hyphens don't
    /// count as breaks, so an id like ST-B01-I01 stays on one line.
    private static func longestWord(_ text: AttributedString, bold: Bool) -> CGFloat {
        let font = UIFont.ui(.subheadline, weight: bold ? .semibold : .regular)
        return String(text.characters)
            .split(whereSeparator: \.isWhitespace)
            .map { ceil((String($0) as NSString).size(withAttributes: [.font: font]).width) }
            .max() ?? 0
    }

    private func edgeShadow(from edge: HorizontalEdge) -> some View {
        let shade = Color.black.opacity(colorScheme == .dark ? 0.55 : 0.14)
        return LinearGradient(
            colors: [shade, .clear],
            startPoint: edge == .leading ? .leading : .trailing,
            endPoint: edge == .leading ? .trailing : .leading
        )
        .frame(width: 24)
        .allowsHitTesting(false)
    }
}

private struct TableRule: LayoutValueKey { static let defaultValue = false }
private struct LongestWord: LayoutValueKey { static let defaultValue: CGFloat = 0 }

/// Cells in rows of `columns`, with each `TableRule` view drawn across between
/// rows. Columns keep their unwrapped width when the table fits `fitWidth`;
/// otherwise each gives up width down to its longest word, in proportion to
/// how much it has to give, the way a browser sizes a table. One too wide even
/// then keeps every column at its longest word, and its scroll view scrolls.
private struct TableLayout: Layout {
    let columns: Int
    let fitWidth: CGFloat
    var columnSpacing: CGFloat = 16
    var rowSpacing: CGFloat = 8

    private struct Line {
        let views: Range<Int>
        let height: CGFloat
        let isRule: Bool
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = columnWidths(subviews)
        let width = widths.reduce(0, +) + columnSpacing * CGFloat(max(columns - 1, 0))
        let height = lines(subviews, widths).reduce(0) { $0 + $1.height }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = columnWidths(subviews)
        var y = bounds.minY
        for line in lines(subviews, widths) {
            if line.isRule {
                subviews[line.views.lowerBound].place(
                    at: CGPoint(x: bounds.minX, y: y + rowSpacing),
                    proposal: ProposedViewSize(width: bounds.width, height: 1)
                )
            } else {
                var x = bounds.minX
                for (column, index) in line.views.enumerated() {
                    subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: widths[column], height: nil))
                    x += widths[column] + columnSpacing
                }
            }
            y += line.height
        }
    }

    private func lines(_ subviews: Subviews, _ widths: [CGFloat]) -> [Line] {
        var lines: [Line] = []
        var start = 0
        while start < subviews.count {
            if subviews[start][TableRule.self] {
                lines.append(Line(views: start..<start + 1, height: 1 + rowSpacing * 2, isRule: true))
                start += 1
                continue
            }
            let end = min(start + columns, subviews.count)
            let height = (start..<end)
                .map { subviews[$0].sizeThatFits(ProposedViewSize(width: widths[$0 - start], height: nil)).height }
                .max() ?? 0
            lines.append(Line(views: start..<end, height: height, isRule: false))
            start = end
        }
        return lines
    }

    private func columnWidths(_ subviews: Subviews) -> [CGFloat] {
        guard columns > 0 else { return [] }
        var ideal = [CGFloat](repeating: 0, count: columns)
        var least = [CGFloat](repeating: 0, count: columns)
        var column = 0
        for view in subviews where !view[TableRule.self] {
            let width = ceil(view.sizeThatFits(.unspecified).width)
            ideal[column] = max(ideal[column], width)
            least[column] = max(least[column], min(width, view[LongestWord.self]))
            column = (column + 1) % columns
        }
        let room = fitWidth - columnSpacing * CGFloat(columns - 1)
        let idealSum = ideal.reduce(0, +)
        let leastSum = least.reduce(0, +)
        if fitWidth <= 0 || idealSum <= room { return ideal }
        if leastSum >= room { return least }
        let share = (room - leastSum) / (idealSum - leastSum)
        return zip(least, ideal).map { $0 + ($1 - $0) * share }
    }
}

/// An image or a video from the bundle; `![caption](clip.mp4)` embeds a video, as on the web.
private struct MarkdownMedia: View {
    let url: URL
    let alt: String

    private var isVideo: Bool { ["mp4", "m4v", "mov", "webm"].contains(url.pathExtension.lowercased()) }

    var body: some View {
        Group {
            if isVideo {
                MarkdownVideo(url: url, label: alt).id(url)
            } else {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit()
                    } else if phase.error != nil {
                        Label(alt.isEmpty ? "Image didn't load" : alt, systemImage: "photo")
                            .font(.ui(.footnote)).foregroundStyle(Studio.mute)
                            .frame(maxWidth: .infinity, minHeight: 80)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                    }
                }
                .accessibilityLabel(alt)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

private struct MarkdownVideo: View {
    let url: URL
    let label: String
    @State private var player: AVPlayer?

    var body: some View {
        VStack(spacing: 0) {
            PlayerView(player: player)
                .aspectRatio(16 / 9, contentMode: .fit)
                .accessibilityLabel(label)
            if let player, let item = player.currentItem {
                PlaybackBar(player: player, item: item)
            }
        }
        .background(Color.black)
        .onAppear {
            if player == nil { player = AVPlayer(url: url) }
        }
        .onDisappear { player?.pause() }
    }
}

/// AVKit can hide its whole overlay even before the first play. Keep inline
/// transport available while leaving its full-screen and AirPlay UI intact.
private struct PlaybackBar: View {
    let player: AVPlayer
    let item: AVPlayerItem
    @State private var playing = false
    @State private var muted = false
    @State private var position: Double = 0
    @State private var duration: Double = 0
    @State private var scrubbing = false
    @State private var timeObserver: Any?

    var body: some View {
        HStack(spacing: 4) {
            Button(action: togglePlayback) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(playing ? "Pause" : "Play")

            Text(Duration.seconds(position).formatted(.time(pattern: .minuteSecond)))
                .font(.ui(.caption).monospacedDigit())
                .accessibilityHidden(true)
            Slider(value: Binding(get: { min(position, duration) }, set: seek),
                   in: 0...(duration > 0 ? duration : 1), onEditingChanged: { scrubbing = $0 })
                .disabled(duration == 0)
                .accessibilityLabel("Playback position")
                .accessibilityValue("\(Int(position)) of \(Int(duration)) seconds")

            Button { player.isMuted.toggle() } label: {
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(muted ? "Unmute" : "Mute")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 4)
        .onReceive(player.publisher(for: \.timeControlStatus)) { playing = $0 != .paused }
        .onReceive(player.publisher(for: \.isMuted)) { muted = $0 }
        .onReceive(item.publisher(for: \.duration)) { duration = $0.seconds.isFinite ? max(0, $0.seconds) : 0 }
        .onAppear {
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { time in
                if !scrubbing, time.seconds.isFinite { position = max(0, time.seconds) }
            }
        }
        .onDisappear {
            if let timeObserver { player.removeTimeObserver(timeObserver) }
            timeObserver = nil
        }
    }

    private func togglePlayback() {
        if playing {
            player.pause()
        } else {
            if duration > 0, player.currentTime() >= item.duration { player.seek(to: .zero) }
            player.play()
        }
    }

    private func seek(to seconds: Double) {
        position = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}
