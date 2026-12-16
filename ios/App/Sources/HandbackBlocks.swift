import SwiftUI

/// Keeps inline Markdown and line breaks while making plain web addresses tappable.
struct LinkedText: View {
    let value: String
    var base: URL? = nil
    @MainActor private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    init(_ value: String, base: URL? = nil) {
        self.value = value
        self.base = base
    }

    var body: some View {
        Text(Self.attributed(value, base: base)).tint(Studio.green)
    }

    @MainActor private static func attributed(_ value: String, base: URL?) -> AttributedString {
        let parsed: AttributedString
        if value.contains("[") && value.contains("](") {
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            parsed = (try? AttributedString(markdown: value, options: options, baseURL: base)) ?? AttributedString(value)
        } else {
            parsed = AttributedString(value)
        }
        let text = NSMutableAttributedString(attributedString: NSAttributedString(parsed))
        guard let detector else {
            return parsed
        }
        for match in detector.matches(in: text.string, range: NSRange(location: 0, length: text.length)) {
            guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  text.attribute(.link, at: match.range.location, effectiveRange: nil) == nil else { continue }
            text.addAttribute(.link, value: url, range: match.range)
        }
        return AttributedString(text)
    }
}

/// A component the agent composed the handback from, mirrored from
/// src/handbackBlocks.ts. Media fields index into the handback's media.
enum HandbackBlock: Decodable, Hashable {
    enum Tone: String, Decodable, Hashable { case good, bad, warn, info }
    struct Stat: Decodable, Hashable { let value: String; let label: String; let was: String?; let change: String?; let tone: Tone? }
    struct Bar: Decodable, Hashable { let label: String; let value: Double; let display: String?; let highlight: Bool? }
    struct Item: Decodable, Hashable { let title: String; let text: String?; let media: Int?; let recommended: Bool? }
    struct Fact: Decodable, Hashable { let label: String; let value: String }
    struct Moment: Decodable, Hashable { let text: String; let when: String? }
    /// A paragraph of a diff, computed by src/textDiff.ts when the handback was posted.
    struct DiffParagraph: Decodable, Hashable {
        enum Kind: String, Decodable { case same, edit, del, ins }
        struct Part: Decodable, Hashable {
            enum Op: String, Decodable { case eq, del, ins }
            let op: Op
            let text: String
        }
        let kind: Kind
        let text: String?
        let parts: [Part]?
    }

    case text(title: String?, body: String)
    case gallery(media: [Int], caption: String?)
    case compare(before: Int, after: Int, caption: String?)
    case stats([Stat])
    case bars(title: String?, items: [Bar])
    case items([Item])
    case facts([Fact])
    case timeline(title: String?, items: [Moment])
    case callout(tone: Tone, title: String, text: String?)
    case diff(title: String?, note: String?, removed: Int, added: Int, paragraphs: [DiffParagraph])
    /// A type added on the server after this build.
    case unknown

    private enum Keys: String, CodingKey { case type, title, body, media, caption, before, after, items, tone, text, note, removed, added, paragraphs }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let title = try c.decodeIfPresent(String.self, forKey: .title)
        let caption = try c.decodeIfPresent(String.self, forKey: .caption)
        switch try c.decode(String.self, forKey: .type) {
        case "text": self = .text(title: title, body: try c.decode(String.self, forKey: .body))
        case "gallery": self = .gallery(media: try c.decode([Int].self, forKey: .media), caption: caption)
        case "compare": self = .compare(before: try c.decode(Int.self, forKey: .before), after: try c.decode(Int.self, forKey: .after), caption: caption)
        case "stats": self = .stats(try c.decode([Stat].self, forKey: .items))
        case "bars": self = .bars(title: title, items: try c.decode([Bar].self, forKey: .items))
        case "items": self = .items(try c.decode([Item].self, forKey: .items))
        case "facts": self = .facts(try c.decode([Fact].self, forKey: .items))
        case "timeline": self = .timeline(title: title, items: try c.decode([Moment].self, forKey: .items))
        case "callout": self = .callout(tone: try c.decodeIfPresent(Tone.self, forKey: .tone) ?? .info, title: title ?? "", text: try c.decodeIfPresent(String.self, forKey: .text))
        case "diff":
            self = .diff(
                title: title,
                note: try c.decodeIfPresent(String.self, forKey: .note),
                removed: try c.decode(Int.self, forKey: .removed),
                added: try c.decode(Int.self, forKey: .added),
                paragraphs: try c.decode([DiffParagraph].self, forKey: .paragraphs)
            )
        default: self = .unknown
        }
    }

    /// Media this block shows in place, so the top gallery doesn't repeat it.
    var mediaUsed: [Int] {
        switch self {
        case .gallery(let media, _): media
        case .compare(let before, let after, _): [before, after]
        case .items(let items): items.compactMap(\.media)
        default: []
        }
    }
}

extension Handback {
    /// Attached media no component or option shows, in order: these lead the handback.
    func isPurged(_ index: Int) -> Bool { media?[safe: index]?.purgedAt != nil }

    var looseMedia: [Int] {
        var used = Set((blocks ?? []).flatMap(\.mediaUsed))
        for option in asks.flatMap(\.options) {
            if let index = option.media, media?[safe: index]?.type == .image {
                used.insert(index)
            }
        }
        return (media ?? []).indices.filter { !used.contains($0) }
    }
}

struct BlockView: View {
    let block: HandbackBlock
    let handback: Handback
    let client: APIClient
    let open: (Int) -> Void

    var body: some View {
        switch block {
        case .text(let title, let body):
            VStack(alignment: .leading, spacing: 8) {
                if let title { SectionTitle(title) }
                LinkedText(body, base: client.base).font(.ui(.body)).foregroundStyle(Studio.slate).fixedSize(horizontal: false, vertical: true)
            }
        case .gallery(let media, let caption):
            MediaMosaic(handback: handback, client: client, indexes: media, caption: caption, open: open)
        case .compare(let before, let after, let caption):
            if [before, after].allSatisfy({ handback.media?[safe: $0]?.type == .image && !handback.isPurged($0) }) {
                CompareSlider(before: client.mediaURL(handback, before), after: client.mediaURL(handback, after), caption: caption, base: client.base)
            } else {
                let indexes = before == after ? [before] : [before, after]
                MediaMosaic(handback: handback, client: client, indexes: indexes, caption: caption, open: open)
            }
        case .stats(let stats):
            StatsView(stats: stats)
        case .bars(let title, let items):
            BarsView(title: title, items: items)
        case .items(let items):
            ItemsView(items: items, handback: handback, client: client, open: open)
        case .facts(let facts):
            VStack(spacing: 0) {
                ForEach(Array(facts.enumerated()), id: \.offset) { i, fact in
                    if i > 0 { Rectangle().fill(Studio.line).frame(height: 1) }
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(fact.label).font(.ui(.subheadline)).foregroundStyle(Studio.mute).frame(width: 110, alignment: .leading)
                        LinkedText(fact.value, base: client.base).font(.ui(.body)).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 11)
                    .padding(.horizontal, 14)
                    .accessibilityElement(children: .combine)
                }
            }
            .studioCard()
        case .timeline(let title, let items):
            TimelineView(title: title, items: items, base: client.base)
        case .callout(let tone, let title, let text):
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: tone == .good ? "checkmark.circle" : tone == .info ? "info.circle" : tone == .warn ? "bell" : "exclamationmark.triangle")
                    .foregroundStyle(Studio.tone(tone))
                    .font(.ui(.body).weight(.medium))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.ui(.body).weight(.semibold)).foregroundStyle(Studio.tone(tone))
                    if let text { LinkedText(text, base: client.base).font(.ui(.subheadline)).foregroundStyle(Studio.ink) }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(Studio.toneBg(tone), in: RoundedRectangle(cornerRadius: Studio.radius))
            .accessibilityElement(children: .combine)
        case .diff(let title, let note, let removed, let added, let paragraphs):
            DiffView(title: title, note: note, removed: removed, added: added, paragraphs: paragraphs)
        case .unknown:
            EmptyView()
        }
    }
}

/// Videos play inline; images sit in a mosaic: one wide, two side by side,
/// three as one big and two stacked, with "+N" past that. Tap to open full screen.
struct MediaMosaic: View {
    let handback: Handback
    let client: APIClient
    let indexes: [Int]
    var caption: String?
    let open: (Int) -> Void

    private var all: [HandbackMedia] { handback.media ?? [] }
    private var present: [Int] { indexes.filter { all.indices.contains($0) } }
    private var videos: [Int] { present.filter { all[$0].type == .video && all[$0].purgedAt == nil } }
    private var images: [Int] { present.filter { all[$0].type == .image && all[$0].purgedAt == nil } }
    private var purged: [Int] { present.filter { all[$0].purgedAt != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if videos.count == 1, let i = videos.first {
                let url = client.mediaURL(handback, i)
                InlineVideo(url: url, layout: .gallery, label: all[i].name).id(url)
            } else if videos.count > 1 {
                // Side by side where the column is wide enough (iPad, Mac), stacked on a phone.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 8)], spacing: 8) {
                    ForEach(videos, id: \.self) { i in
                        let url = client.mediaURL(handback, i)
                        InlineVideo(url: url, layout: .tile, label: all[i].name).id(url)
                    }
                }
            }
            mosaic
            ForEach(purged, id: \.self) { i in PurgedMediaTile(media: all[i]) }
            if let caption {
                LinkedText(caption, base: client.base).font(.ui(.footnote)).foregroundStyle(Studio.mute)
            }
        }
    }

    @ViewBuilder private var mosaic: some View {
        let shown = Array(images.prefix(3))
        let more = images.count - shown.count
        switch shown.count {
        case 1:
            tile(shown[0], more: 0, fill: false).frame(maxHeight: 520)
        case 2:
            HStack(spacing: 4) {
                tile(shown[0], more: 0, fill: true)
                tile(shown[1], more: 0, fill: true)
            }
            .aspectRatio(8 / 3, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 18))
        case 3:
            HStack(spacing: 4) {
                tile(shown[0], more: 0, fill: true)
                VStack(spacing: 4) {
                    tile(shown[1], more: 0, fill: true)
                    tile(shown[2], more: more, fill: true)
                }
                .frame(maxWidth: .infinity)
                .layoutPriority(-1)
            }
            .aspectRatio(16 / 10, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 18))
        default:
            EmptyView()
        }
    }

    private func tile(_ i: Int, more: Int, fill: Bool) -> some View {
        Button { open(i) } label: {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil)
                .aspectRatio(fill ? nil : 4 / 3, contentMode: .fit)
                .overlay {
                    AsyncImage(url: client.mediaURL(handback, i)) { phase in
                        if let image = phase.image {
                            image.resizable().aspectRatio(contentMode: fill ? .fill : .fit)
                        } else if phase.error != nil {
                            Image(systemName: "photo").foregroundStyle(Studio.mute)
                        } else {
                            ProgressView()
                        }
                    }
                }
                .overlay {
                    if more > 0 {
                        ZStack {
                            Color.black.opacity(0.45)
                            Text("+\(more)").font(.ui(.title2).bold()).foregroundStyle(.white)
                        }
                    }
                }
                .background(Studio.wash)
                .clipShape(RoundedRectangle(cornerRadius: fill ? 0 : 18))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(all[i].name)")
    }
}

/// Where a screenshot or video was until `artifacts purge` deleted it to free space.
struct PurgedMediaTile: View {
    let media: HandbackMedia

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(media.type == .video ? "Video" : "Image") deleted to free space").font(.ui(.subheadline).weight(.semibold))
            Text(media.name).font(.ui(.footnote)).foregroundStyle(Studio.mute)
        }
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
        .padding(.horizontal, 16)
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Studio.line, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .accessibilityElement(children: .combine)
    }
}

/// Two images of the same screen: before on the left, after on the right.
/// Only the handle drags, so touching the image scrolls the page instead of
/// jumping the line. The slider is also an adjustable control for VoiceOver.
struct CompareSlider: View {
    let before: URL
    let after: URL
    let caption: String?
    let base: URL
    @State private var at: CGFloat = 0.5
    @State private var size: CGSize = .zero

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: after) { phase in
                if let image = phase.image { image.resizable().scaledToFit() } else { Color.black.aspectRatio(2, contentMode: .fit).overlay { ProgressView().tint(.white) } }
            }
            .overlay(alignment: .leading) {
                AsyncImage(url: before) { phase in
                    if let image = phase.image { image.resizable().scaledToFit() }
                }
                .mask(alignment: .leading) { Rectangle().frame(width: size.width * at) }
            }
            .overlay(alignment: .leading) {
                Rectangle().fill(.white).frame(width: 2)
                    .offset(x: size.width * at - 1)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .leading) {
                Circle().fill(.white).frame(width: 36, height: 36).shadow(radius: 4)
                    .overlay { Image(systemName: "arrow.left.and.right").font(.ui(.footnote).weight(.bold)).foregroundStyle(.black) }
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("compare")).onChanged { value in
                        guard size.width > 0 else { return }
                        at = min(1, max(0, value.location.x / size.width))
                    })
                    .offset(x: size.width * at - 22)
            }
            .overlay(alignment: .bottomLeading) { tag("Before").padding(10) }
            .overlay(alignment: .bottomTrailing) { tag("After").padding(10) }
            .coordinateSpace(.named("compare"))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .accessibilityElement()
            .accessibilityLabel("Compare before and after")
            .accessibilityValue("\(Int(at * 100)) percent before")
            .accessibilityAdjustableAction { direction in
                at = min(1, max(0, at + (direction == .increment ? 0.1 : -0.1)))
            }
            LinkedText([caption, "Drag the handle to compare."].compactMap { $0 }.joined(separator: " · "), base: base)
                .font(.ui(.footnote)).foregroundStyle(Studio.mute)
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text).font(.ui(.caption).weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(.black.opacity(0.6), in: Capsule())
    }
}

struct StatsView: View {
    let stats: [HandbackBlock.Stat]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: stats.count == 1 ? 1 : 2), spacing: 8) {
            ForEach(stats, id: \.self) { stat in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let was = stat.was { Text(was).font(.ui(.title3, design: .serif)).foregroundStyle(Studio.mute).strikethrough() }
                        Text(stat.value).font(.serif(.largeTitle)).monospacedDigit().foregroundStyle(Studio.ink)
                        if let change = stat.change {
                            Text(change).font(.ui(.footnote).weight(.semibold))
                                .foregroundStyle(Studio.tone(stat.tone))
                                .padding(.horizontal, 7).padding(.vertical, 1)
                                .background(stat.tone == nil ? Studio.line : Studio.toneBg(stat.tone), in: Capsule())
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    Text(stat.label).font(.ui(.subheadline)).foregroundStyle(Studio.slate).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .studioCard()
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct BarsView: View {
    let title: String?
    let items: [HandbackBlock.Bar]

    var body: some View {
        let top = max(items.map(\.value).max() ?? 1, .leastNonzeroMagnitude)
        VStack(alignment: .leading, spacing: 10) {
            if let title { SectionTitle(title) }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                ForEach(items, id: \.self) { item in
                    GridRow {
                        Text(item.label).font(.ui(.subheadline).weight(item.highlight == true ? .semibold : .regular))
                        Capsule().fill(Studio.wash)
                            .frame(height: 8)
                            .overlay(alignment: .leading) {
                                GeometryReader { geo in
                                    Capsule().fill(item.highlight == true ? Studio.green : Studio.ink)
                                        .frame(width: max(6, geo.size.width * item.value / top))
                                }
                            }
                        Text(item.display ?? item.value.formatted()).font(.ui(.footnote).weight(item.highlight == true ? .semibold : .regular)).monospacedDigit().foregroundStyle(item.highlight == true ? Studio.green : Studio.slate)
                            .gridColumnAlignment(.trailing)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(item.label): \(item.display ?? item.value.formatted())")
                }
            }
        }
    }
}

struct ItemsView: View {
    let items: [HandbackBlock.Item]
    let handback: Handback
    let client: APIClient
    let open: (Int) -> Void

    var body: some View {
        if items.contains(where: hasPicture) { strip } else { textList }
    }

    private func hasPicture(_ item: HandbackBlock.Item) -> Bool {
        item.media.map { handback.media?[safe: $0] != nil && !handback.isPurged($0) } ?? false
    }

    /// Words alone are read, not swiped: every item in full, one under the other.
    private var textList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                if i > 0 { Studio.line.frame(height: 1) }
                VStack(alignment: .leading, spacing: 4) {
                    if item.recommended == true { RecommendedTag() }
                    Text(item.title).font(.ui(.body).weight(.semibold)).foregroundStyle(Studio.ink)
                    if let text = item.text { LinkedText(text, base: client.base).font(.ui(.subheadline)).foregroundStyle(Studio.slate) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .studioCard()
    }

    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(items, id: \.self) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        if let m = item.media, handback.media?[safe: m]?.type == .video, !handback.isPurged(m) {
                            let url = client.mediaURL(handback, m)
                            InlineVideo(url: url, layout: .tile, label: item.title).id(url)
                        } else if let m = item.media, !handback.isPurged(m) {
                            Button { open(m) } label: {
                                Color.clear.aspectRatio(5 / 4, contentMode: .fit)
                                    .overlay {
                                        AsyncImage(url: client.mediaURL(handback, m)) { phase in
                                            if let image = phase.image { image.resizable().scaledToFill() } else { ProgressView() }
                                        }
                                    }
                                    .background(Studio.wash)
                                    .clipShape(RoundedRectangle(cornerRadius: Studio.radius))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Open \(item.title)")
                        }
                        if item.recommended == true { RecommendedTag().padding(.top, 4) }
                        Text(item.title).font(.ui(.body).weight(.semibold)).foregroundStyle(Studio.ink).padding(.top, item.recommended == true ? 0 : 4)
                        if let text = item.text { LinkedText(text, base: client.base).font(.ui(.subheadline)).foregroundStyle(Studio.slate) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .containerRelativeFrame(.horizontal) { width, _ in min(width * 0.78, 320) }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .padding(.horizontal, -16)
    }
}

struct TimelineView: View {
    let title: String?
    let items: [HandbackBlock.Moment]
    let base: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title { SectionTitle(title).padding(.bottom, 10) }
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 0) {
                        Group {
                            if i == items.count - 1 { Circle().fill(Studio.ink) } else { Circle().strokeBorder(Studio.ink, lineWidth: 1.5) }
                        }
                        .frame(width: 9, height: 9).padding(.top, 6)
                        if i < items.count - 1 { Rectangle().fill(Studio.line).frame(width: 1).frame(maxHeight: .infinity) }
                    }
                    .frame(width: 9)
                    VStack(alignment: .leading, spacing: 1) {
                        if let when = item.when { Text(when).font(.ui(.footnote)).foregroundStyle(Studio.mute) }
                        LinkedText(item.text, base: base).font(.ui(.body)).foregroundStyle(Studio.ink)
                    }
                    .padding(.bottom, i < items.count - 1 ? 14 : 0)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Text changes: removed words struck through on red, added on green.
/// Changed paragraphs show with one unchanged neighbour either side, dimmed;
/// longer unchanged stretches and runs of removed paragraphs fold behind a
/// button, so a long script with two edits, or a rewrite, reads in a glance.
/// Same rules as DiffBlock in viewer/src/components/HandbackParts.tsx.
struct DiffView: View {
    let title: String?
    let note: String?
    let removed: Int
    let added: Int
    let paragraphs: [HandbackBlock.DiffParagraph]
    @State private var open = Set<Int>()

    private enum Row: Hashable {
        case para(Int, context: Bool)
        case fold(from: Int, count: Int)
        case removed(from: Int, count: Int, words: Int)
    }

    private static let foldRemoved = 3

    private var rows: [Row] {
        func changed(_ k: Int) -> Bool { paragraphs.indices.contains(k) && paragraphs[k].kind != .same }
        func near(_ i: Int) -> Bool { changed(i - 1) || changed(i + 1) }
        var rows: [Row] = []
        var i = 0
        while i < paragraphs.count {
            var dels = i
            while dels < paragraphs.count, paragraphs[dels].kind == .del, !open.contains(dels) { dels += 1 }
            if dels - i >= Self.foldRemoved {
                let words = paragraphs[i..<dels].reduce(0) { $0 + Self.wordCount($1.text ?? "") }
                rows.append(.removed(from: i, count: dels - i, words: words))
                i = dels
                continue
            }
            if paragraphs[i].kind != .same || near(i) || open.contains(i) {
                rows.append(.para(i, context: paragraphs[i].kind == .same))
                i += 1
                continue
            }
            var end = i
            while end < paragraphs.count, paragraphs[end].kind == .same, !near(end), !open.contains(end) { end += 1 }
            rows.append(end - i == 1 ? .para(i, context: true) : .fold(from: i, count: end - i))
            i = end
        }
        return rows
    }

    private static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(title ?? "Changes")
                Spacer(minLength: 8)
                if removed + added > 0 {
                    (Text("−\(removed)").foregroundStyle(Studio.bad).fontWeight(.semibold)
                        + Text(" ") + Text("+\(added)").foregroundStyle(Studio.green).fontWeight(.semibold)
                        + Text(" words").foregroundStyle(Studio.mute))
                        .font(.ui(.footnote)).monospacedDigit()
                        .accessibilityLabel("\(removed) words removed, \(added) words added")
                }
            }
            if let note { Text(note).font(.ui(.subheadline)).foregroundStyle(Studio.slate).fixedSize(horizontal: false, vertical: true) }
            VStack(alignment: .leading, spacing: 0) {
                if removed + added == 0 {
                    Text("No changes.").font(.ui(.subheadline)).foregroundStyle(Studio.mute).padding(.vertical, 12).padding(.horizontal, 16)
                }
                ForEach(Array((removed + added == 0 ? [] : rows).enumerated()), id: \.element) { n, row in
                    if n > 0 { Rectangle().fill(Studio.line).frame(height: 1) }
                    rowView(row)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: Studio.radius))
            .studioCard()
        }
    }

    @ViewBuilder private func rowView(_ row: Row) -> some View {
        switch row {
        case .fold(let from, let count):
            foldButton("⋯  \(count) unchanged paragraphs", range: from..<(from + count), color: Studio.slate, background: Studio.wash)
        case .removed(let from, let count, let words):
            foldButton("−  \(count) paragraphs removed (\(words) words)", range: from..<(from + count), color: Studio.bad, background: Studio.badBg)
                .overlay(alignment: .leading) { Rectangle().fill(Studio.bad).frame(width: 3) }
        case .para(let i, let context):
            let p = paragraphs[i]
            switch p.kind {
            case .del, .ins:
                let removedText = p.kind == .del
                Text(p.text ?? "")
                    .strikethrough(removedText, color: Studio.bad.opacity(0.5))
                    .foregroundStyle(removedText ? Studio.bad : Studio.green)
                    .diffParagraph()
                    .background { Rectangle().fill(removedText ? Studio.badBg : Studio.greenBg) }
                    .overlay(alignment: .leading) { Rectangle().fill(removedText ? Studio.bad : Studio.green).frame(width: 3) }
                    .accessibilityLabel("\(removedText ? "Removed" : "Added"): \(p.text ?? "")")
            case .edit:
                Text(Self.attributed(p.parts ?? [])).diffParagraph()
            case .same:
                Text(p.text ?? "").foregroundStyle(context ? Studio.mute : Studio.ink).diffParagraph()
            }
        }
    }

    private func foldButton(_ label: String, range: Range<Int>, color: Color, background: Color) -> some View {
        Button { open.formUnion(range) } label: {
            Text(label).font(.ui(.subheadline)).foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 16)
                .background { Rectangle().fill(background) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func attributed(_ parts: [HandbackBlock.DiffParagraph.Part]) -> AttributedString {
        var out = AttributedString()
        var previous: HandbackBlock.DiffParagraph.Part.Op?
        for part in parts {
            if previous == .del, part.op == .ins, !(out.characters.last?.isWhitespace ?? true), !(part.text.first?.isWhitespace ?? true) {
                out += AttributedString(" ")
            }
            previous = part.op
            var piece = AttributedString(part.text)
            switch part.op {
            case .eq:
                piece.foregroundColor = Studio.ink
            case .del:
                piece.foregroundColor = Studio.bad
                piece.backgroundColor = Studio.badBg
                piece.strikethroughStyle = .single
            case .ins:
                piece.foregroundColor = Studio.green
                piece.backgroundColor = Studio.greenBg
            }
            out += piece
        }
        return out
    }
}

private extension View {
    func diffParagraph() -> some View {
        self.font(.ui(.body))
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 11)
            .padding(.horizontal, 16)
    }
}

struct RecommendedTag: View {
    var body: some View {
        Label("Recommended", systemImage: "leaf")
            .font(.ui(.footnote, design: .serif).weight(.medium))
            .italic()
            .labelStyle(TightLabel())
            .foregroundStyle(Studio.green)
    }
}

/// A link the agent left: the report, build or page to open.
struct LinkCard: View {
    let link: HandbackLink
    @Environment(AppModel.self) private var model

    private var route: AppLink? {
        model.client.flatMap { AppLink(link.url, server: $0.base) }
    }

    private var icon: String {
        switch route {
        case .artifact: "doc.text"
        case .handback: "bubble.left.and.text.bubble.right"
        case .project: "folder"
        case nil: "arrow.up.right"
        }
    }

    var body: some View {
        Link(destination: link.url) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.ui(.body).weight(.semibold))
                    .frame(width: 36, height: 36)
                    .background(Studio.wash, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 1) {
                    Text(link.label).font(.ui(.body).weight(.semibold)).foregroundStyle(Studio.ink)
                    if route == nil {
                        Text(link.url.host() ?? link.url.absoluteString).font(.ui(.footnote)).foregroundStyle(Studio.mute).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.ui(.footnote).weight(.semibold)).foregroundStyle(Studio.mute)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(minHeight: 60)
            .studioCard()
        }
    }
}

/// An icon close to its words, for small inline tags.
struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}
