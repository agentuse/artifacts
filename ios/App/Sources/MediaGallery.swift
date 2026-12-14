import AVKit
import SwiftUI

/// Index of the image open full screen, for fullScreenCover(item:).
struct ViewingMedia: Identifiable {
    let index: Int
    var id: Int { index }
}

/// Left, Right and Escape for the full-screen images. A SwiftUI shortcut never
/// fired on the Mac: the cover doesn't take the keyboard's first responder there,
/// and arrow keys go to scrolling first. This controller takes first responder
/// when the cover appears and claims the keys ahead of the system.
struct PagerKeys: UIViewControllerRepresentable {
    let onStep: (Int) -> Void
    let onClose: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onStep = onStep
        controller.onClose = onClose
    }

    final class Controller: UIViewController {
        var onStep: (Int) -> Void = { _ in }
        var onClose: () -> Void = {}

        override var canBecomeFirstResponder: Bool { true }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            becomeFirstResponder()
        }

        override var keyCommands: [UIKeyCommand]? {
            [
                command(UIKeyCommand.inputLeftArrow, #selector(previousImage)),
                command(UIKeyCommand.inputRightArrow, #selector(nextImage)),
                command(UIKeyCommand.inputEscape, #selector(close)),
            ]
        }

        private func command(_ input: String, _ action: Selector) -> UIKeyCommand {
            let command = UIKeyCommand(input: input, modifierFlags: [], action: action)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }

        @objc private func previousImage() { onStep(-1) }
        @objc private func nextImage() { onStep(1) }
        @objc private func close() { onClose() }
    }
}

/// AVKit's own player controller, because SwiftUI's VideoPlayer has no full screen button.
struct PlayerView: UIViewControllerRepresentable {
    let player: AVPlayer?

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.exitsFullScreenWhenPlaybackEnds = false
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player {
            controller.player = player
        }
    }
}

/// An inline player at the panel's width, with a button to go full screen.
struct InlineVideo: View {
    let url: URL
    /// nil sizes it 16:9 to its column instead, for videos side by side.
    var height: CGFloat? = 360
    @State private var player: AVPlayer?

    var body: some View {
        sized(PlayerView(player: player).frame(maxWidth: .infinity))
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .onAppear {
                if player == nil {
                    player = AVPlayer(url: url)
                }
            }
            .onDisappear { player?.pause() }
    }

    /// aspectRatio(nil) would size the player from its ideal size, which is
    /// zero on the Mac, so a fixed height must not go through it at all.
    @ViewBuilder private func sized(_ view: some View) -> some View {
        if let height {
            view.frame(height: height)
        } else {
            view.aspectRatio(16 / 9, contentMode: .fit)
        }
    }
}

/// Shares the image itself, not its link, so the sheet offers Save Image to
/// Photos. Dimmed until the file has loaded.
struct ImageShareButton: View {
    let url: URL
    let name: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                let picture = Image(uiImage: image)
                ShareLink(item: picture, preview: SharePreview(name, image: picture)) {
                    Image(systemName: "square.and.arrow.up")
                }
            } else {
                Image(systemName: "square.and.arrow.up").opacity(0.35)
            }
        }
        .accessibilityLabel("Share or save the image")
        .task(id: url) {
            image = nil
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
            image = UIImage(data: data)
        }
    }
}

struct FullScreenImages: View {
    let handback: Handback
    let client: APIClient
    let indexes: [Int]
    @State var start: Int
    /// Set while the handback waits on an answer: a drawing on the image goes with it.
    let attach: ((Sketch) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var sketchBase: SketchBase?
    @State private var position: Int?

    init(handback: Handback, client: APIClient, indexes: [Int], start: Int, attach: ((Sketch) -> Void)? = nil) {
        self.handback = handback
        self.client = client
        self.indexes = indexes
        self.attach = attach
        _start = State(initialValue: start)
        _position = State(initialValue: start)
    }

    var body: some View {
        NavigationStack {
            // A paging scroll view, not a page TabView: the TabView moves its
            // dots but not the picture when the selection changes in code.
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(indexes, id: \.self) { index in
                        AsyncImage(url: client.mediaURL(handback, index)) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFit()
                            } else {
                                ProgressView().tint(.white)
                            }
                        }
                        .containerRelativeFrame([.horizontal, .vertical])
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition(id: $position)
            .onChange(of: position) { _, now in
                if let now { start = now }
            }
            .overlay(alignment: .bottom) { pageDots }
            .background { PagerKeys(onStep: step, onClose: { dismiss() }) }
            .background(Color.black)
            .ignoresSafeArea(edges: .bottom)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(handback.media?[safe: start]?.name ?? "").font(.ui(.subheadline)).foregroundStyle(.white)
                }
                if attach != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { Task { await annotate() } } label: { Image(systemName: "pencil.tip.crop.circle") }
                            .accessibilityLabel("Draw on this image for the agent")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ImageShareButton(url: client.mediaURL(handback, start), name: handback.media?[safe: start]?.name ?? "Image")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .fullScreenCover(item: $sketchBase) { base in
            SketchEditor(base: base.image, action: "Attach", notePlaceholder: "Note for the agent (optional)") { sketch in
                attach?(sketch)
                dismiss()
            }
        }
        .blocksReloadCommand()
    }

    private func step(_ by: Int) {
        guard indexes.count > 1, let at = indexes.firstIndex(of: start) else { return }
        let next = indexes[(at + by + indexes.count) % indexes.count]
        withAnimation { position = next }
    }

    @ViewBuilder private var pageDots: some View {
        if indexes.count > 1 {
            HStack(spacing: 8) {
                ForEach(indexes, id: \.self) { index in
                    Circle()
                        .fill(index == start ? Color.white : Color.white.opacity(0.35))
                        .frame(width: 7, height: 7)
                }
            }
            .padding(.bottom, 12)
            .accessibilityElement()
            .accessibilityLabel("Image \((indexes.firstIndex(of: start) ?? 0) + 1) of \(indexes.count)")
        }
    }

    /// The image itself at full size, not a picture of the screen.
    private func annotate() async {
        guard let (data, _) = try? await URLSession.shared.data(from: client.mediaURL(handback, start)),
              let image = UIImage(data: data) else { return }
        sketchBase = SketchBase(image: image)
    }
}
