import PencilKit
import SwiftUI
import UIKit

/// What the user drew over a picture of the screen, flattened to one image,
/// plus the note typed with it. The app sends it with a comment or a reply;
/// the agent on the Mac is given the image's path and opens it itself.
struct Sketch: Identifiable {
    let id = UUID()
    let image: UIImage
    let note: String

    /// JPEG keeps a full iPad screen under a megabyte; the server takes PNG or JPEG.
    var base64: String? { image.jpegData(compressionQuality: 0.8)?.base64EncodedString() }
}

/// A picture of the screen to draw on, for fullScreenCover(item:).
struct SketchBase: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// A reader sketch contains only the rendered document. The toolbar, menus and
/// floating exit control live outside this surface, even when they overlap it.
@MainActor
final class ReaderSnapshot {
    fileprivate weak var surface: UIView?

    func image() async -> UIImage? {
        // Return from the action first so UIKit can start dismissing any toolbar overflow.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        guard let surface, surface.window != nil, !surface.bounds.isEmpty else { return nil }
        let renderer = UIGraphicsImageRenderer(bounds: surface.bounds, format: .init(for: surface.traitCollection))
        return renderer.image { _ in
            surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true)
        }
    }
}

struct ReaderSurface<Content: View>: UIViewControllerRepresentable {
    let snapshot: ReaderSnapshot
    let content: Content

    struct Document: View {
        let content: Content
        let environment: EnvironmentValues
        var body: some View { content.environment(\.self, environment) }
    }

    func makeUIViewController(context: Context) -> UIHostingController<Document> {
        let host = UIHostingController(rootView: Document(content: content, environment: context.environment))
        // The surrounding reader already lays out this surface inside the desired safe area.
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        snapshot.surface = host.view
        return host
    }

    func updateUIViewController(_ host: UIHostingController<Document>, context: Context) {
        snapshot.surface = host.view
        host.rootView = Document(content: content, environment: context.environment)
    }
}

@MainActor
enum ScreenCapture {
    /// What's on screen inside `rect` (window points). Draws the window's own
    /// hierarchy, so it includes web views without any script in the page.
    static func image(of rect: CGRect) -> UIImage? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return nil }
        let area = rect.isEmpty ? window.bounds : rect.intersection(window.bounds)
        guard !area.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat(for: window.traitCollection)
        return UIGraphicsImageRenderer(bounds: area, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
    }
}

/// Draw on a still picture with Apple Pencil (or a finger, or the mouse on
/// the Mac), add a note, and send. The picture is frozen, so nothing scrolls
/// under the pen.
struct SketchEditor: View {
    let base: UIImage
    /// "Send" for a comment, "Attach" for a handback answer.
    let action: String
    var notePlaceholder = "What should change? (optional)"
    let done: (Sketch) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var board = SketchBoard()
    @State private var note = ""
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    let fitted = Self.fit(base.size, in: proxy.size)
                    ZStack {
                        Image(uiImage: base).resizable().frame(width: fitted.width, height: fitted.height)
                        SketchCanvas(board: board).frame(width: fitted.width, height: fitted.height)
                    }
                    .overlay(Rectangle().strokeBorder(Studio.line))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear { board.resize(to: fitted) }
                    .onChange(of: fitted) { board.resize(to: fitted) }
                }
                .padding(12)
                .background(Studio.ground)
                tools
                HStack(spacing: 8) {
                    TextField(notePlaceholder, text: $note, axis: .vertical)
                        .lineLimit(1...4)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Studio.line))
                        .disabled(sending)
                    Button(action: send) {
                        Group {
                            if sending { ProgressView() } else { Text(action).font(.ui(.body).weight(.semibold)) }
                        }
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                        .foregroundStyle(Studio.onFill)
                        .background(Studio.fill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(sending)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                if let error {
                    Text(error).font(.ui(.footnote)).foregroundStyle(Studio.bad).padding(.bottom, 8)
                }
            }
            .navigationTitle("Draw on it")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(sending)
                }
            }
        }
        .blocksReloadCommand()
    }

    private var tools: some View {
        HStack(spacing: 4) {
            ForEach(SketchBoard.Tool.allCases, id: \.self) { tool in
                Button { board.tool = tool } label: {
                    Image(systemName: tool.symbol)
                        .font(.ui(.title3))
                        .foregroundStyle(tool.tint ?? Studio.ink)
                        .frame(width: 44, height: 44)
                        .background(board.tool == tool ? Studio.wash : .clear, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tool.label)
                .accessibilityAddTraits(board.tool == tool ? .isSelected : [])
            }
            Spacer(minLength: 8)
            Button { board.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44) }
                .disabled(!board.hasStrokes)
                .accessibilityLabel("Undo the last stroke")
            Button { board.clear() } label: { Image(systemName: "trash").frame(width: 44, height: 44) }
                .disabled(!board.hasStrokes)
                .accessibilityLabel("Clear the drawing")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func send() {
        sending = true
        error = nil
        let sketch = Sketch(image: board.flatten(onto: base), note: note.trimmingCharacters(in: .whitespacesAndNewlines))
        Task {
            do {
                try await done(sketch)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            sending = false
        }
    }

    static func fit(_ size: CGSize, in box: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let scale = min(box.width / size.width, box.height / size.height)
        return CGSize(width: (size.width * scale).rounded(.down), height: (size.height * scale).rounded(.down))
    }
}

/// The canvas and the chosen tool. Ink is drawn in light mode on purpose:
/// PencilKit flips dark ink in dark mode, and the agent should see the colours
/// the user picked.
@Observable
@MainActor
final class SketchBoard {
    enum Tool: CaseIterable {
        case red, blue, black, highlighter, eraser

        var symbol: String {
            switch self {
            case .red, .blue, .black: "pencil.tip"
            case .highlighter: "highlighter"
            case .eraser: "eraser"
            }
        }
        var label: String {
            switch self {
            case .red: "Red pen"
            case .blue: "Blue pen"
            case .black: "Black pen"
            case .highlighter: "Highlighter"
            case .eraser: "Eraser"
            }
        }
        var tint: Color? {
            switch self {
            case .red: .red
            case .blue: .blue
            case .black: .black
            case .highlighter: .yellow
            case .eraser: nil
            }
        }
        var pkTool: PKTool {
            switch self {
            case .red: PKInkingTool(.pen, color: .systemRed, width: 4)
            case .blue: PKInkingTool(.pen, color: .systemBlue, width: 4)
            case .black: PKInkingTool(.pen, color: .black, width: 4)
            case .highlighter: PKInkingTool(.marker, color: .systemYellow, width: 24)
            case .eraser: PKEraserTool(.vector)
            }
        }
    }

    let canvas = PKCanvasView()
    var tool: Tool = .red { didSet { canvas.tool = tool.pkTool } }
    var hasStrokes = false
    var canvasSize: CGSize = .zero

    init() {
        canvas.tool = tool.pkTool
        canvas.drawingPolicy = .anyInput
        canvas.isOpaque = false
        canvas.backgroundColor = .clear
        canvas.overrideUserInterfaceStyle = .light
        canvas.isScrollEnabled = false
    }

    func changed() { hasStrokes = !canvas.drawing.strokes.isEmpty }

    /// The picture shrinks when the keyboard opens or the iPad turns; the ink
    /// scales with it so every mark stays on what it was drawn over.
    func resize(to size: CGSize) {
        guard size.width > 0 else { return }
        if canvasSize.width > 0, size != canvasSize {
            let scale = size.width / canvasSize.width
            canvas.drawing = canvas.drawing.transformed(using: CGAffineTransform(scaleX: scale, y: scale))
        }
        canvasSize = size
    }

    func undo() {
        var drawing = canvas.drawing
        guard !drawing.strokes.isEmpty else { return }
        drawing.strokes.removeLast()
        canvas.drawing = drawing
        changed()
    }

    func clear() {
        canvas.drawing = PKDrawing()
        changed()
    }

    /// The picture at its full resolution with the ink scaled up onto it.
    func flatten(onto base: UIImage) -> UIImage {
        let shown = canvasSize.width > 0 ? canvasSize : base.size
        let inkScale = base.scale * base.size.width / shown.width
        var ink = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            ink = canvas.drawing.image(from: CGRect(origin: .zero, size: shown), scale: inkScale)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = base.scale
        return UIGraphicsImageRenderer(size: base.size, format: format).image { _ in
            base.draw(in: CGRect(origin: .zero, size: base.size))
            ink.draw(in: CGRect(origin: .zero, size: base.size))
        }
    }
}

struct SketchCanvas: UIViewRepresentable {
    let board: SketchBoard

    func makeCoordinator() -> Coordinator { Coordinator(board: board) }

    func makeUIView(context: Context) -> PKCanvasView {
        board.canvas.delegate = context.coordinator
        return board.canvas
    }

    func updateUIView(_ view: PKCanvasView, context: Context) {}

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let board: SketchBoard
        init(board: SketchBoard) { self.board = board }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            MainActor.assumeIsolated { board.changed() }
        }
    }
}

/// A sketch already sent, in a comment or a reply bubble.
struct SketchThumbnail: View {
    let url: URL

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image { image.resizable().scaledToFit() } else { Studio.wash.frame(height: 120) }
        }
        .frame(maxWidth: 280, maxHeight: 220)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityLabel("Your drawing")
    }
}
