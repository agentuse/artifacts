import SwiftUI

/// The three icon designs (ios/design/icons). The card is the default because
/// it shows the AgentUse mark unaltered; the others are alternate icons iOS
/// lets an app switch to.
enum AppIconChoice: String, CaseIterable, Identifiable {
    case card, green, black

    var id: String { rawValue }

    /// The asset catalog's icon set; nil is the primary icon.
    var iconName: String? {
        switch self {
        case .card: nil
        case .green: "AppIcon-Green"
        case .black: "AppIcon-Black"
        }
    }

    var preview: String {
        switch self {
        case .green: "IconPreview-a"
        case .black: "IconPreview-b"
        case .card: "IconPreview-c"
        }
    }

    var label: String {
        switch self {
        case .green: "Green"
        case .black: "AgentUse black"
        case .card: "Card"
        }
    }

    static var current: AppIconChoice {
        allCases.first { $0.iconName == UIApplication.shared.alternateIconName } ?? .card
    }

    @MainActor
    func apply() async {
        guard UIApplication.shared.supportsAlternateIcons, UIApplication.shared.alternateIconName != iconName else { return }
        try? await UIApplication.shared.setAlternateIconName(iconName)
    }
}

struct AppIconPicker: View {
    @State private var current = AppIconChoice.current

    var body: some View {
        HStack(spacing: 16) {
            ForEach(AppIconChoice.allCases) { choice in
                Button {
                    current = choice
                    Task { await choice.apply() }
                } label: {
                    VStack(spacing: 8) {
                        Image(choice.preview)
                            .resizable()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Studio.line))
                            .overlay(
                                RoundedRectangle(cornerRadius: 17, style: .continuous)
                                    .strokeBorder(current == choice ? Studio.ink : .clear, lineWidth: 3)
                                    .padding(-4)
                            )
                        Text(choice.label)
                            .font(.ui(.footnote))
                            .foregroundStyle(current == choice ? Studio.ink : Studio.slate)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(choice.label) icon")
                .accessibilityAddTraits(current == choice ? .isSelected : [])
            }
        }
        .padding(.vertical, 8)
    }
}
