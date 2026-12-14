import SwiftUI

struct ReaderFullScreenExit: View {
    let reservedFrames: [CGRect]
    let exitsCanvasFrame: Bool
    let action: () -> Void
    let onEscape: () -> Void
    let onFrameStep: (Int) -> Void

    @AppStorage private var storedX: Double
    @AppStorage private var storedY: Double
    @GestureState private var drag = CGSize.zero
    @Namespace private var dragSpace

    init(reservedFrames: [CGRect] = [], exitsCanvasFrame: Bool = false, action: @escaping () -> Void,
         onEscape: @escaping () -> Void, onFrameStep: @escaping (Int) -> Void) {
        self.reservedFrames = reservedFrames
        self.exitsCanvasFrame = exitsCanvasFrame
        self.action = action
        self.onEscape = onEscape
        self.onFrameStep = onFrameStep
        _storedX = AppStorage(wrappedValue: 0, exitsCanvasFrame ? "artifacts.canvasFrameExitX" : "artifacts.readerExitX.v2")
        _storedY = AppStorage(wrappedValue: 1, exitsCanvasFrame ? "artifacts.canvasFrameExitY" : "artifacts.readerExitY.v2")
    }

    var body: some View {
        GeometryReader { geometry in
            let frame = geometry.frame(in: .global)
            let localControls = reservedFrames.map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) }
            let layout = ReaderFullScreenExitLayout(size: geometry.size, reservedFrames: localControls)
            let fraction = CGPoint(x: storedX, y: storedY)
            button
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
        .expandsIntoReaderRail(true)
    }

    private var button: some View {
        let label = exitsCanvasFrame ? "Exit frame full screen" : "Exit reader full screen"
        return Button(action: action) {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Studio.ink)
                .frame(width: ReaderFullScreenExitLayout.buttonSize, height: ReaderFullScreenExitLayout.buttonSize)
                .background(Studio.ground.opacity(0.75), in: Circle())
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Studio.line))
                .shadow(color: .black.opacity(0.28), radius: 8, y: 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier("artifact-reader-exit")
        .accessibilityHint("Drag to move")
        .accessibilitySortPriority(1)
        .accessibilityAction(.escape, onEscape)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard exitsCanvasFrame, press.modifiers.isEmpty else { return .ignored }
            onFrameStep(press.key == .leftArrow ? -1 : 1)
            return .handled
        }
    }
}

struct ReaderFullScreenExitLayout {
    static let buttonSize: CGFloat = 48
    private static let edgeInset: CGFloat = 16 + buttonSize / 2
    private static let controlClearance: CGFloat = 8 + buttonSize / 2

    private let horizontal: ClosedRange<CGFloat>
    private let vertical: ClosedRange<CGFloat>
    private let excludedCenters: [CGRect]

    init(size: CGSize, reservedFrames: [CGRect] = []) {
        horizontal = Self.bounds(for: size.width)
        vertical = Self.bounds(for: size.height)
        excludedCenters = reservedFrames.filter { !$0.isEmpty }.map {
            $0.insetBy(dx: -Self.controlClearance, dy: -Self.controlClearance)
        }
    }

    func center(at fraction: CGPoint, translatedBy translation: CGSize = .zero) -> CGPoint {
        let rest = avoidingControls(CGPoint(
            x: Self.coordinate(at: fraction.x, in: horizontal),
            y: Self.coordinate(at: fraction.y, in: vertical)
        ))
        return avoidingControls(CGPoint(
            x: Self.clamp(rest.x + translation.width, in: horizontal),
            y: Self.clamp(rest.y + translation.height, in: vertical)
        ))
    }

    private func avoidingControls(_ center: CGPoint) -> CGPoint {
        guard overlapsControl(center) else { return center }

        // The nearest clear point is on an edge of an exclusion rect or the reader.
        let xCandidates = [center.x, horizontal.lowerBound, horizontal.upperBound]
            + excludedCenters.flatMap { [$0.minX, $0.maxX] }.filter(horizontal.contains)
        let yCandidates = [center.y, vertical.lowerBound, vertical.upperBound]
            + excludedCenters.flatMap { [$0.minY, $0.maxY] }.filter(vertical.contains)
        return xCandidates
            .flatMap { x in yCandidates.map { y in CGPoint(x: x, y: y) } }
            .filter { !overlapsControl($0) }
            .min { Self.distanceSquared(from: center, to: $0) < Self.distanceSquared(from: center, to: $1) }
            ?? center
    }

    private func overlapsControl(_ center: CGPoint) -> Bool {
        excludedCenters.contains {
            $0.minX < center.x && center.x < $0.maxX && $0.minY < center.y && center.y < $0.maxY
        }
    }

    private static func distanceSquared(from start: CGPoint, to end: CGPoint) -> CGFloat {
        let dx = end.x - start.x
        let dy = end.y - start.y
        return dx * dx + dy * dy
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

    private static func coordinate(at fraction: CGFloat, in bounds: ClosedRange<CGFloat>) -> CGFloat {
        let center = bounds.lowerBound + (bounds.upperBound - bounds.lowerBound) * fraction
        return clamp(center, in: bounds)
    }

    private static func clamp(_ coordinate: CGFloat, in bounds: ClosedRange<CGFloat>) -> CGFloat {
        min(max(bounds.lowerBound, coordinate), bounds.upperBound)
    }

    private static func fraction(at center: CGFloat, in bounds: ClosedRange<CGFloat>, otherwise previous: CGFloat) -> CGFloat {
        let travel = bounds.upperBound - bounds.lowerBound
        return travel > 0 ? (center - bounds.lowerBound) / travel : previous
    }
}
