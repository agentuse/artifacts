import SwiftUI

/// The web Inbox's B2 colours, so the app and the viewer read as one product.
/// Light values match viewer/src/styles.css; dark ones follow its dark mode.
enum Theme {
    static let accent = Color("AccentColor")
    static let chipBackground = Color(light: 0xFEF3C7, dark: 0x3A2C10)
    static let chipText = Color(light: 0x92400E, dark: 0xFBBF24)
    static let waitMark = Color(light: 0xB45309, dark: 0xF59E0B)
    static let badBackground = Color(light: 0xFEE2E2, dark: 0x3D1D1A)
    static let badText = Color(light: 0x991B1B, dark: 0xFCA5A5)
    static let answeredBackground = Color(light: 0xE7F5EC, dark: 0x0F2A1C)
    static let answeredText = Color(light: 0x065F2F, dark: 0x5CE08F)
    /// iOS's secondary label at 60% is under 4.5:1 on grey; this one isn't.
    static let secondaryText = Color(light: 0x3C3C43, dark: 0xD1D1D6)
    static let tertiaryText = Color(light: 0x6C6C70, dark: 0xAEAEB2)
    static let control = Color(light: 0xAEAEB2, dark: 0x636366)
}

extension Font {
    /// A text style at a size that reads well on the Mac. Mac Catalyst maps
    /// text styles to AppKit sizes (body 13, footnote 10), which read tiny
    /// next to the web Inbox; iPhone and iPad keep Dynamic Type.
    static func ui(_ style: TextStyle, design: Design = .default) -> Font {
        guard Platform.isMac else { return .system(style, design: design) }
        return .system(size: macSize(style), weight: style == .headline ? .semibold : .regular, design: design)
    }

    private static func macSize(_ style: TextStyle) -> CGFloat {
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

/// A status tag, filled, as in the web Inbox.
struct StatusChip: View {
    let status: HandbackStatus
    var muted = false

    var body: some View {
        Text(status.label)
            .font(.ui(.footnote).weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .foregroundStyle(foreground)
            .background(background, in: RoundedRectangle(cornerRadius: 6))
    }

    private var foreground: Color {
        if status == .failed { return Theme.badText }
        return muted ? Theme.secondaryText : Theme.chipText
    }

    private var background: Color {
        if status == .failed { return Theme.badBackground }
        return muted ? Color(.tertiarySystemFill) : Theme.chipBackground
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
