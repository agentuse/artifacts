import SwiftUI

/// The three icon designs (ios/design/icons). The green one is the default;
/// the others are alternate icons iOS lets an app switch to.
enum AppIconChoice: String, CaseIterable, Identifiable {
    case green, black, card

    var id: String { rawValue }

    /// The asset catalog's icon set; nil is the primary icon.
    var iconName: String? {
        switch self {
        case .green: nil
        case .black: "AppIcon-B"
        case .card: "AppIcon-C"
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
        allCases.first { $0.iconName == UIApplication.shared.alternateIconName } ?? .green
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
                            .overlay(
                                RoundedRectangle(cornerRadius: 17, style: .continuous)
                                    .strokeBorder(current == choice ? Theme.accent : .clear, lineWidth: 3)
                                    .padding(-4)
                            )
                        Text(choice.label)
                            .font(.footnote)
                            .foregroundStyle(current == choice ? Color.primary : Theme.secondaryText)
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
