import SwiftUI

struct ReaderFullScreenExit<MenuItems: View>: View {
    let action: () -> Void
    @ViewBuilder let menuItems: () -> MenuItems

    // New keys give existing installs the new default once, until the next drag.
    @AppStorage("artifacts.readerExitX.v2") private var storedX = 0.0
    @AppStorage("artifacts.readerExitY.v2") private var storedY = 1.0
    @Environment(\.layoutDirection) private var layoutDirection
    @GestureState private var drag = CGSize.zero
    @Namespace private var dragSpace

    var body: some View {
        GeometryReader { geometry in
            let layout = ReaderFullScreenExitLayout(size: geometry.size)
            let fraction = CGPoint(x: storedX, y: storedY)

            Button(action: action) {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Studio.ink)
                    .frame(width: ReaderFullScreenExitLayout.buttonSize, height: ReaderFullScreenExitLayout.buttonSize)
                    .background(Studio.ground.opacity(0.75), in: Circle())
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Studio.line))
                    .shadow(color: .black.opacity(0.28), radius: 8, y: 2)
                    .contentShape(Rectangle())
                    .contentShape(.contextMenuPreview, Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Exit full screen")
            .accessibilityLabel("Exit full screen")
            .accessibilityIdentifier("artifact-reader-exit")
            .accessibilityHint("Artifact actions are available in the context menu")
            .accessibilitySortPriority(1)
            .accessibilityAction(.escape, action)
            .contextMenu(menuItems: menuItems)
            .environment(\.layoutDirection, layoutDirection)
            .highPriorityGesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .named(dragSpace))
                    .updating($drag) { value, state, _ in state = value.translation }
                    .onEnded { value in
                        let center = layout.center(at: fraction, translatedBy: value.translation)
                        let updated = layout.fraction(at: center, preserving: fraction)
                        storedX = updated.x
                        storedY = updated.y
                    }
            )
            .position(layout.center(at: fraction, translatedBy: drag))
        }
        .coordinateSpace(.named(dragSpace))
        // The saved position refers to physical screen edges in every language.
        .environment(\.layoutDirection, .leftToRight)
    }
}

struct ReaderFullScreenExitLayout {
    static let buttonSize: CGFloat = 48
    private static let edgeInset: CGFloat = 16 + buttonSize / 2

    private let horizontal: ClosedRange<CGFloat>
    private let vertical: ClosedRange<CGFloat>

    init(size: CGSize) {
        horizontal = Self.bounds(for: size.width)
        vertical = Self.bounds(for: size.height)
    }

    func center(at fraction: CGPoint, translatedBy translation: CGSize = .zero) -> CGPoint {
        CGPoint(
            x: Self.coordinate(at: fraction.x, plus: translation.width, in: horizontal),
            y: Self.coordinate(at: fraction.y, plus: translation.height, in: vertical)
        )
    }

    func fraction(at center: CGPoint, preserving previous: CGPoint) -> CGPoint {
        CGPoint(
            x: Self.fraction(at: center.x, in: horizontal, otherwise: previous.x),
            y: Self.fraction(at: center.y, in: vertical, otherwise: previous.y)
        )
    }

    private static func bounds(for length: CGFloat) -> ClosedRange<CGFloat> {
        let inset = min(edgeInset, length / 2)
        return inset...(length - inset)
    }

    private static func coordinate(at fraction: CGFloat, plus translation: CGFloat, in bounds: ClosedRange<CGFloat>) -> CGFloat {
        let center = bounds.lowerBound + (bounds.upperBound - bounds.lowerBound) * fraction + translation
        return min(max(bounds.lowerBound, center), bounds.upperBound)
    }

    private static func fraction(at center: CGFloat, in bounds: ClosedRange<CGFloat>, otherwise previous: CGFloat) -> CGFloat {
        let travel = bounds.upperBound - bounds.lowerBound
        return travel > 0 ? (center - bounds.lowerBound) / travel : previous
    }
}
