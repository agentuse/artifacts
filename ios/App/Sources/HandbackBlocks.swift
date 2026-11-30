import SwiftUI

/// A component the agent composed the handback from, mirrored from
/// src/handbackBlocks.ts. Media fields index into the handback's media.
enum HandbackBlock: Decodable, Hashable {
    enum Tone: String, Decodable, Hashable { case good, bad, warn, info }
    struct Stat: Decodable, Hashable { let value: String; let label: String; let was: String?; let change: String?; let tone: Tone? }
    struct Bar: Decodable, Hashable { let label: String; let value: Double; let display: String?; let highlight: Bool? }
    struct Item: Decodable, Hashable { let title: String; let text: String?; let media: Int?; let recommended: Bool? }
    struct Fact: Decodable, Hashable { let label: String; let value: String }
    struct Moment: Decodable, Hashable { let text: String; let when: String? }

    case text(title: String?, body: String)
    case gallery(media: [Int], caption: String?)
    case compare(before: Int, after: Int, caption: String?)
    case stats([Stat])
    case bars(title: String?, items: [Bar])
    case items([Item])
    case facts([Fact])
    case timeline(title: String?, items: [Moment])
    case callout(tone: Tone, title: String, text: String?)
    /// A type added on the server after this build.
    case unknown

    private enum Keys: String, CodingKey { case type, title, body, media, caption, before, after, items, tone, text }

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
        for ask in asks { for option in ask.options { if let m = option.media { used.insert(m) } } }
        return (media ?? []).indices.filter { !used.contains($0) }
    }
}

/// Soft fills and tones for the components, matching the web Inbox's.
enum BlockStyle {
    static let soft = Color(light: 0xF4F4F4, dark: 0x1C1C1E)
    static let soft2 = Color(light: 0xECECEC, dark: 0x2A2A2E)
    static let line = Color(light: 0xE5E5E5, dark: 0x2A2A2E)
    static let good = Color(light: 0x1F7A4D, dark: 0x4ADE80)
    static let bad = Color(light: 0xC6352B, dark: 0xF87171)
    static let warn = Color(light: 0xA15C07, dark: 0xFBBF24)
    static let goodSoft = Color(light: 0xE7F4EC, dark: 0x16271D)
    static let badSoft = Color(light: 0xFDECEA, dark: 0x2E1A19)
    static let warnSoft = Color(light: 0xFDF3E1, dark: 0x2C2412)
    static let infoSoft = Color(light: 0xEEF2F7, dark: 0x1B2230)
    static let radius: CGFloat = 16

    static func color(_ tone: HandbackBlock.Tone?) -> Color {
        switch tone {
        case .good: good
        case .bad: bad
        case .warn: warn
        default: Theme.secondaryText
        }
    }

    static func fill(_ tone: HandbackBlock.Tone?) -> Color {
        switch tone {
        case .good: goodSoft
        case .bad: badSoft
        case .warn: warnSoft
        default: infoSoft
        }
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
                if let title { Text(title).font(.ui(.headline)) }
                Text(body).font(.ui(.body)).fixedSize(horizontal: false, vertical: true)
            }
        case .gallery(let media, let caption):
            MediaMosaic(handback: handback, client: client, indexes: media, caption: caption, open: open)
        case .compare(let before, let after, let caption) where handback.isPurged(before) || handback.isPurged(after):
            MediaMosaic(handback: handback, client: client, indexes: [before, after], caption: caption, open: open)
        case .compare(let before, let after, let caption):
            CompareSlider(before: client.mediaURL(handback, before), after: client.mediaURL(handback, after), caption: caption)
        case .stats(let stats):
            StatsView(stats: stats)
        case .bars(let title, let items):
            BarsView(title: title, items: items)
        case .items(let items):
            ItemsView(items: items, handback: handback, client: client, open: open)
        case .facts(let facts):
            VStack(spacing: 0) {
                ForEach(Array(facts.enumerated()), id: \.offset) { i, fact in
                    if i > 0 { Divider().overlay(BlockStyle.line) }
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(fact.label).font(.ui(.subheadline)).foregroundStyle(Theme.tertiaryText).frame(width: 110, alignment: .leading)
                        Text(fact.value).font(.ui(.body)).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 9)
                    .accessibilityElement(children: .combine)
                }
            }
        case .timeline(let title, let items):
            TimelineView(title: title, items: items)
        case .callout(let tone, let title, let text):
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: tone == .good ? "checkmark.circle.fill" : tone == .info ? "info.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(tone == .info ? Theme.secondaryText : BlockStyle.color(tone))
                    .font(.ui(.body))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.ui(.body).weight(.semibold))
                    if let text { Text(text).font(.ui(.subheadline)).foregroundStyle(Theme.secondaryText) }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(BlockStyle.fill(tone), in: RoundedRectangle(cornerRadius: BlockStyle.radius))
            .accessibilityElement(children: .combine)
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
                InlineVideo(url: client.mediaURL(handback, i))
                    .accessibilityLabel(all[i].name)
            } else if videos.count > 1 {
                // Side by side where the column is wide enough (iPad, Mac), stacked on a phone.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 8)], spacing: 8) {
                    ForEach(videos, id: \.self) { i in
                        InlineVideo(url: client.mediaURL(handback, i), height: nil)
                            .accessibilityLabel(all[i].name)
                    }
                }
            }
            mosaic
            ForEach(purged, id: \.self) { i in PurgedMediaTile(media: all[i]) }
            if let caption {
                Text(caption).font(.ui(.footnote)).foregroundStyle(Theme.tertiaryText)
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
                            Image(systemName: "photo").foregroundStyle(Theme.tertiaryText)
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
                .background(BlockStyle.soft)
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
            Text(media.name).font(.ui(.footnote)).foregroundStyle(Theme.tertiaryText)
        }
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
        .padding(.horizontal, 16)
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(BlockStyle.line, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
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
            Text([caption, "Drag the handle to compare."].compactMap { $0 }.joined(separator: " · "))
                .font(.ui(.footnote)).foregroundStyle(Theme.tertiaryText)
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
                        if let was = stat.was { Text(was).font(.ui(.title3)).foregroundStyle(Theme.tertiaryText) }
                        Text(stat.value).font(.ui(.title).weight(.semibold)).monospacedDigit()
                        if let change = stat.change {
                            Text(change).font(.ui(.footnote).weight(.semibold))
                                .foregroundStyle(BlockStyle.color(stat.tone))
                                .padding(.horizontal, 7).padding(.vertical, 1)
                                .background(stat.tone == nil ? BlockStyle.soft2 : BlockStyle.fill(stat.tone), in: Capsule())
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    Text(stat.label).font(.ui(.footnote)).foregroundStyle(Theme.tertiaryText).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(BlockStyle.soft, in: RoundedRectangle(cornerRadius: BlockStyle.radius))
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
            if let title { Text(title).font(.ui(.headline)) }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                ForEach(items, id: \.self) { item in
                    GridRow {
                        Text(item.label).font(.ui(.subheadline).weight(item.highlight == true ? .semibold : .regular))
                        Capsule().fill(BlockStyle.soft)
                            .frame(height: 10)
                            .overlay(alignment: .leading) {
                                GeometryReader { geo in
                                    Capsule().fill(item.highlight == true ? BlockStyle.warn : Color.primary.opacity(0.78))
                                        .frame(width: max(6, geo.size.width * item.value / top))
                                }
                            }
                        Text(item.display ?? item.value.formatted()).font(.ui(.footnote)).monospacedDigit().foregroundStyle(Theme.tertiaryText)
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
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(items, id: \.self) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        if let m = item.media, handback.media?[safe: m]?.type == .video, !handback.isPurged(m) {
                            InlineVideo(url: client.mediaURL(handback, m), height: nil)
                                .accessibilityLabel(item.title)
                        } else if let m = item.media, !handback.isPurged(m) {
                            Button { open(m) } label: {
                                Color.clear.aspectRatio(5 / 4, contentMode: .fit)
                                    .overlay {
                                        AsyncImage(url: client.mediaURL(handback, m)) { phase in
                                            if let image = phase.image { image.resizable().scaledToFill() } else { ProgressView() }
                                        }
                                    }
                                    .background(BlockStyle.soft)
                                    .clipShape(RoundedRectangle(cornerRadius: BlockStyle.radius))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Open \(item.title)")
                        }
                        Text(item.title).font(.ui(.body).weight(.semibold)).padding(.top, 4)
                        if let text = item.text { Text(text).font(.ui(.subheadline)).foregroundStyle(Theme.tertiaryText) }
                        if item.recommended == true { RecommendedTag() }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title { Text(title).font(.ui(.headline)).padding(.bottom, 10) }
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 0) {
                        Circle().fill(Color.primary).frame(width: 9, height: 9).padding(.top, 6)
                        if i < items.count - 1 { Rectangle().fill(BlockStyle.line).frame(width: 1).frame(maxHeight: .infinity) }
                    }
                    .frame(width: 9)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.text).font(.ui(.body))
                        if let when = item.when { Text(when).font(.ui(.footnote)).foregroundStyle(Theme.tertiaryText) }
                    }
                    .padding(.bottom, i < items.count - 1 ? 14 : 0)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct RecommendedTag: View {
    var body: some View {
        Text("Recommended")
            .font(.ui(.caption).weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(BlockStyle.line))
    }
}

/// A link the agent left: the report, build or page to open.
struct LinkCard: View {
    let link: HandbackLink

    var body: some View {
        Link(destination: link.url) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.up.right")
                    .font(.ui(.body).weight(.semibold))
                    .frame(width: 36, height: 36)
                    .background(BlockStyle.soft, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 1) {
                    Text(link.label).font(.ui(.body).weight(.semibold)).foregroundStyle(Color.primary)
                    Text(link.url.host() ?? link.url.absoluteString).font(.ui(.footnote)).foregroundStyle(Theme.tertiaryText).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.ui(.footnote).weight(.semibold)).foregroundStyle(Theme.tertiaryText)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(minHeight: 60)
            .overlay(RoundedRectangle(cornerRadius: BlockStyle.radius).strokeBorder(BlockStyle.line))
        }
    }
}
