import SwiftUI

/// Studio: warm paper, ink and a serif voice (the look chosen on the
/// "Studio" design canvas, after Granola and Bear). The web viewer uses the
/// same tokens in viewer/src/styles.css. Every text pair passes 4.5:1.
enum Studio {
    static let ground = Color(light: 0xF4F2EC, dark: 0x151412)
    static let surface = Color(light: 0xFBFAF7, dark: 0x1E1C19)
    static let raised = Color(light: 0xFFFFFF, dark: 0x24221E)
    static let wash = Color(light: 0xECE9E1, dark: 0x27251F)
    static let line = Color(light: 0xE2DED4, dark: 0x34312A)
    /// Outlines that have to be seen (an empty check circle): 3:1 on surface.
    static let control = Color(light: 0x9C968A, dark: 0x6B665C)
    static let ink = Color(light: 0x1F1D1A, dark: 0xF2EFE8)
    static let slate = Color(light: 0x4A463F, dark: 0xD0CBC1)
    static let mute = Color(light: 0x6B665C, dark: 0x9C968A)
    /// Buttons: an ink pill with paper text.
    static let fill = Color(light: 0x1F1D1A, dark: 0xF2EFE8)
    static let onFill = Color(light: 0xFBFAF7, dark: 0x151412)
    static let brand = Color(light: 0x00A854, dark: 0x05DF72)
    static let green = Color(light: 0x2B6A37, dark: 0x7FD39A)
    static let greenBg = Color(light: 0xE3EDDF, dark: 0x1C2B1F)
    static let wait = Color(light: 0x94570F, dark: 0xE9B86B)
    static let waitBg = Color(light: 0xF4E6CF, dark: 0x2E2516)
    static let bad = Color(light: 0xA9372B, dark: 0xF09A8C)
    static let badBg = Color(light: 0xF5DFD9, dark: 0x321D19)
    static let info = Color(light: 0x2F5A8A, dark: 0x9EC1E8)
    static let infoBg = Color(light: 0xE2EAF2, dark: 0x1A2430)

    static let radius: CGFloat = 18

    static func tone(_ tone: HandbackBlock.Tone?) -> Color {
        switch tone {
        case .good: green
        case .bad: bad
        case .warn: wait
        case .info: info
        case nil: slate
        }
    }

    static func toneBg(_ tone: HandbackBlock.Tone?) -> Color {
        switch tone {
        case .good: greenBg
        case .bad: badBg
        case .warn: waitBg
        default: infoBg
        }
    }

    /// What UIKit draws for SwiftUI (navigation titles, the segmented
    /// control, tab badges) goes through appearance: titles in New York, the
    /// segmented control as a raised pill on wash, badges amber.
    static func styleUIKit() {
        let segmented = UISegmentedControl.appearance()
        segmented.selectedSegmentTintColor = UIColor(raised)
        segmented.backgroundColor = UIColor(wash)
        segmented.setTitleTextAttributes([.foregroundColor: UIColor(slate)], for: .normal)
        segmented.setTitleTextAttributes([.foregroundColor: UIColor(ink), .font: UIFont.systemFont(ofSize: 13, weight: .semibold)], for: .selected)
        let tabs = UITabBarAppearance()
        tabs.configureWithDefaultBackground()
        for item in [tabs.stackedLayoutAppearance, tabs.inlineLayoutAppearance, tabs.compactInlineLayoutAppearance] {
            item.normal.badgeBackgroundColor = UIColor(wait)
            item.normal.badgeTextAttributes = [.foregroundColor: UIColor(onFill)]
        }
        UITabBar.appearance().standardAppearance = tabs
        UITabBar.appearance().scrollEdgeAppearance = tabs
        let large = UIFont.preferredFont(forTextStyle: .largeTitle)
        let inline = UIFont.preferredFont(forTextStyle: .headline)
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = [.font: serif(large, size: Platform.isMac ? 30 : large.pointSize, weight: .medium)]
        bar.titleTextAttributes = [.font: UIFont.systemFont(ofSize: inline.pointSize, weight: .semibold)]
    }

    private static func serif(_ font: UIFont, size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.serif) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }
}

extension Font {
    /// A text style at a size that reads well on the Mac. Mac Catalyst maps
    /// text styles to AppKit sizes (body 13, footnote 10), which read tiny
    /// next to the web Inbox; iPhone and iPad keep Dynamic Type.
    static func ui(_ style: TextStyle, design: Design = .default) -> Font {
        guard Platform.isMac else { return .system(style, design: design) }
        return .system(size: macSize(style), weight: style == .headline ? .semibold : .regular, design: design)
    }

    /// New York: titles, section names, the ask's kind.
    static func serif(_ style: TextStyle) -> Font { ui(style, design: .serif).weight(.medium) }

    fileprivate static func macSize(_ style: TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 30
        case .title: 25
        case .title2: 21
        case .title3: 18
        case .headline, .body: 15
        case .callout: 14
        case .subheadline: 13.5
        case .footnote: 12.5
        case .caption: 12
        case .caption2: 11
        @unknown default: 15
        }
    }
}

extension UIFont {
    /// The UIKit twin of `Font.ui`, for measuring text before SwiftUI lays it out.
    static func ui(_ style: Font.TextStyle, weight: Weight = .regular) -> UIFont {
        let size = Platform.isMac ? Font.macSize(style) : preferredFont(forTextStyle: style.uiKit).pointSize
        return systemFont(ofSize: size, weight: weight)
    }
}

private extension Font.TextStyle {
    var uiKit: UIFont.TextStyle {
        switch self {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .body: .body
        case .callout: .callout
        case .subheadline: .subheadline
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        @unknown default: .body
        }
    }
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

/// A section name in serif italic, with an optional count beside it.
struct SectionTitle: View {
    let title: String
    var count: Int?

    init(_ title: String, count: Int? = nil) {
        self.title = title
        self.count = count
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.serif(.title3)).italic().foregroundStyle(Studio.ink)
            if let count {
                Text("\(count)").font(.ui(.footnote).monospacedDigit()).foregroundStyle(Studio.mute)
            }
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The ask's kind as one serif italic word in its tone: "Decide", "Failed".
struct StatusWord: View {
    let status: HandbackStatus

    var body: some View {
        Text(status.label).font(.ui(.subheadline, design: .serif).weight(.medium)).italic().foregroundStyle(status.tint)
    }
}

/// A status tag as a soft pill, for headers where a word alone would float.
struct StatusChip: View {
    let status: HandbackStatus
    var muted = false

    var body: some View {
        Text(status.label)
            .font(.ui(.footnote).weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .foregroundStyle(muted && status != .failed ? Studio.slate : status.tint)
            .background(muted && status != .failed ? Studio.wash : status.tintBg, in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }
}

/// A small mark for where a handback stands: amber with a halo while it
/// waits, red when it failed, a green ring once answered, hollow when done.
struct StatusDot: View {
    enum Kind { case waiting, failed, answered, done }
    let kind: Kind

    var body: some View {
        ZStack {
            switch kind {
            case .waiting:
                Circle().fill(Studio.waitBg).frame(width: 15, height: 15)
                Circle().fill(Studio.wait).frame(width: 9, height: 9)
            case .failed:
                Circle().fill(Studio.badBg).frame(width: 15, height: 15)
                Circle().fill(Studio.bad).frame(width: 9, height: 9)
            case .answered:
                Circle().strokeBorder(Studio.green, lineWidth: 2).frame(width: 10, height: 10)
            case .done:
                Circle().strokeBorder(Studio.control, lineWidth: 1.5).frame(width: 9, height: 9)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

extension HandbackStatus {
    var tint: Color {
        switch self {
        case .failed: Studio.bad
        case .done: Studio.green
        case .fyi: Studio.info
        default: Studio.wait
        }
    }

    var tintBg: Color {
        switch self {
        case .failed: Studio.badBg
        case .done: Studio.greenBg
        case .fyi: Studio.infoBg
        default: Studio.waitBg
        }
    }
}

/// The ink pill. Secondary is a ring on the surface, soft a wash fill.
struct PillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, soft, danger }
    var kind: Kind = .primary
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.ui(.subheadline).weight(.semibold))
            .padding(.horizontal, 16)
            .frame(minHeight: 40)
            .foregroundStyle(foreground)
            .background(background, in: Capsule())
            .overlay { if kind == .secondary { Capsule().strokeBorder(Studio.line) } }
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
            .contentShape(Capsule())
    }

    private var foreground: Color {
        switch kind {
        case .primary: Studio.onFill
        case .danger: Studio.bad
        default: Studio.ink
        }
    }

    private var background: Color {
        switch kind {
        case .primary: Studio.fill
        case .secondary: Studio.surface
        case .soft: Studio.wash
        case .danger: Studio.badBg
        }
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    static var pill: PillButtonStyle { PillButtonStyle() }
    static func pill(_ kind: PillButtonStyle.Kind) -> PillButtonStyle { PillButtonStyle(kind: kind) }
}

/// A 44pt round icon button on the surface with a hairline ring.
struct RoundIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.ui(.body).weight(.medium))
            .foregroundStyle(Studio.ink)
            .frame(width: 44, height: 44)
            .background(Studio.surface, in: Circle())
            .overlay(Circle().strokeBorder(Studio.line))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Circle())
    }
}

extension View {
    /// A card: surface, hairline, 18pt corners.
    func studioCard(_ fill: Color = Studio.surface, radius: CGFloat = Studio.radius) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Studio.line))
    }

    /// A list or form on the paper ground with surface rows.
    func studioList() -> some View {
        scrollContentBackground(.hidden).background(Studio.ground)
    }
}

extension Date {
    /// "now", "4m", "2h", "3d", then a date: the dense form rows use.
    var shortAge: String {
        let seconds = max(0, Date().timeIntervalSince(self))
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h" }
        if seconds < 7 * 86_400 { return "\(Int(seconds / 86_400))d" }
        return formatted(.dateTime.month(.abbreviated).day())
    }
}
