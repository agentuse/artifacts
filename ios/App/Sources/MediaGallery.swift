import AVKit
import SwiftUI

/// Index of the image open full screen, for fullScreenCover(item:).
struct ViewingMedia: Identifiable {
    let index: Int
    var id: Int { index }
}

/// Catalyst covers need a first responder to handle Escape and image paging keys.
private struct MediaKeys: UIViewControllerRepresentable {
    var onStep: ((Int) -> Void)?
    let onClose: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onStep = onStep
        controller.onClose = onClose
    }

    final class Controller: UIViewController {
        var onStep: ((Int) -> Void)?
        var onClose: () -> Void = {}

        override var canBecomeFirstResponder: Bool { true }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            becomeFirstResponder()
        }

        override var keyCommands: [UIKeyCommand]? {
            var keys = [command(UIKeyCommand.inputEscape, #selector(close))]
            if onStep != nil {
                keys.append(command(UIKeyCommand.inputLeftArrow, #selector(previousImage)))
                keys.append(command(UIKeyCommand.inputRightArrow, #selector(nextImage)))
            }
            return keys
        }

        private func command(_ input: String, _ action: Selector) -> UIKeyCommand {
            let command = UIKeyCommand(input: input, modifierFlags: [], action: action)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }

        @objc private func previousImage() { onStep?(-1) }
        @objc private func nextImage() { onStep?(1) }
        @objc private func close() { onClose() }
    }
}

/// AVKit temporarily covers the inline view during system full screen.
/// SwiftUI also calls onDisappear then, but the clip should keep playing.
@MainActor
private final class VideoPresentation: NSObject, @MainActor AVPlayerViewControllerDelegate {
    private(set) var isFullScreen = false

    func playerViewController(_ playerViewController: AVPlayerViewController,
                              willBeginFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator) {
        isFullScreen = true
        coordinator.animate(alongsideTransition: nil) { [weak self] context in
            if context.isCancelled { self?.isFullScreen = false }
        }
    }

    func playerViewController(_ playerViewController: AVPlayerViewController,
                              willEndFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator) {
        // Closing AVKit can pause the player as it moves back inline. Read
        // the rate at exit so a pause or speed change in full screen wins.
        let rate = playerViewController.player?.rate ?? 0
        coordinator.animate(alongsideTransition: nil) { [weak self, weak playerViewController] context in
            self?.isFullScreen = context.isCancelled
            if !context.isCancelled, rate > 0, let player = playerViewController?.player,
               player.timeControlStatus == .paused {
                player.rate = rate
            }
        }
    }
}

/// Keep AVKit's standard playback and route controls in both presentations.
private struct PlayerView: UIViewControllerRepresentable {
    let player: AVPlayer?
    var presentation: VideoPresentation?

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.delegate = presentation
        if presentation != nil { controller.view.accessibilityIdentifier = "inline-video" }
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

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player = nil
    }
}

/// An inline player at the panel's width, with a button to go full screen.
struct InlineVideo: View {
    enum Layout {
        case reader, markdown, gallery, tile

        var showsTransport: Bool { self == .reader || self == .markdown }
    }

    let url: URL
    let layout: Layout
    let label: String
    var preparedPlayer: AVPlayer?
    var onLoadFailure: (() -> Void)?
    @State private var player: AVPlayer?
    @State private var presentation = VideoPresentation()
    @State private var ready = false
    @State private var isFullScreen = false

    var body: some View {
        VStack(spacing: 0) {
            // Give only the visible controller the player. The playback bar and
            // both presentations keep the same item, position and audio state.
            sized(PlayerView(player: isFullScreen ? nil : player, presentation: presentation)
                .frame(maxWidth: .infinity))
                .accessibilityLabel(videoLabel)
                .overlay(alignment: .topTrailing) {
                    if !layout.showsTransport, ready, let expand {
                        VideoExpandButton(action: expand)
                            .background(.black.opacity(0.65), in: Circle())
                            .padding(6)
                    }
                }
            if layout.showsTransport, let player, let item = player.currentItem {
                PlaybackBar(player: player, item: item, openFullScreen: expand)
                    .disabled(!ready)
            }
        }
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: layout == .reader ? 0 : 12))
        .background {
            if let item = player?.currentItem {
                Color.clear.onReceive(item.publisher(for: \.status)) { status in
                    ready = status == .readyToPlay
                    if status == .failed {
                        isFullScreen = false
                        onLoadFailure?()
                    }
                }
            }
        }
        .overlay {
            if layout == .reader && !ready { ProgressView().tint(.white) }
        }
        .onAppear {
            if player == nil { player = preparedPlayer ?? AVPlayer(url: url) }
        }
        .onDisappear {
            if !isFullScreen && !presentation.isFullScreen { player?.pause() }
        }
        .fullScreenCover(isPresented: $isFullScreen) {
            if let player {
                FullScreenVideo(player: player, label: videoLabel)
            }
        }
    }

    // iOS supplies its own expand button beside AirPlay when the controls
    // appear. Only Catalyst needs the app's separate full-screen presentation.
    private var expand: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        return { isFullScreen = true }
        #else
        return nil
        #endif
    }

    private var videoLabel: String { label.isEmpty ? "Video" : label }

    /// aspectRatio(nil) would size the player from its ideal size, which is
    /// zero on the Mac, so a fixed height must not go through it at all.
    @ViewBuilder private func sized(_ view: some View) -> some View {
        switch layout {
        case .reader: view.frame(maxHeight: .infinity)
        case .gallery: view.frame(height: 360)
        case .markdown, .tile: view.aspectRatio(16 / 9, contentMode: .fit)
        }
    }
}

private struct VideoExpandButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .accessibilityLabel("Full Screen Video")
        .accessibilityIdentifier("video-enter-full-screen")
    }
}

private struct FullScreenVideo: View {
    let player: AVPlayer
    let label: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PlayerView(player: player)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel(label)
            .safeAreaInset(edge: .top, spacing: 0) {
                Button { dismiss() } label: {
                    Text("Done")
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .foregroundStyle(.white)
                .accessibilityIdentifier("video-exit-full-screen")
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .ignoresSafeArea(.container, edges: .horizontal)
            .background { MediaKeys(onClose: { dismiss() }) }
            .background { Color.black.ignoresSafeArea() }
            .statusBarHidden()
            .blocksReloadCommand()
    }
}

/// AVKit can hide its whole overlay even before the first play. Keep inline
/// transport available while leaving its full-screen and AirPlay UI intact.
private struct PlaybackBar: View {
    let player: AVPlayer
    let item: AVPlayerItem
    let openFullScreen: (() -> Void)?
    @State private var playing = false
    @State private var muted = false
    @State private var position: Double = 0
    @State private var duration: Double = 0
    @State private var scrubbing = false
    @State private var timeObserver: Any?

    var body: some View {
        HStack(spacing: 4) {
            Button(action: togglePlayback) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(playing ? "Pause" : "Play")

            Text(Duration.seconds(position).formatted(.time(pattern: .minuteSecond)))
                .font(.ui(.caption).monospacedDigit())
                .accessibilityHidden(true)
            Slider(value: Binding(get: { min(position, duration) }, set: seek),
                   in: 0...(duration > 0 ? duration : 1), onEditingChanged: { scrubbing = $0 })
                .disabled(duration == 0)
                .accessibilityLabel("Playback position")
                .accessibilityValue("\(Int(position)) of \(Int(duration)) seconds")

            Button { player.isMuted.toggle() } label: {
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(muted ? "Unmute" : "Mute")

            if let openFullScreen { VideoExpandButton(action: openFullScreen) }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 4)
        .onReceive(player.publisher(for: \.timeControlStatus)) { playing = $0 != .paused }
        .onReceive(player.publisher(for: \.isMuted)) { muted = $0 }
        .onReceive(item.publisher(for: \.duration)) { duration = $0.seconds.isFinite ? max(0, $0.seconds) : 0 }
        .onAppear {
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { time in
                if !scrubbing, time.seconds.isFinite { position = max(0, time.seconds) }
            }
        }
        .onDisappear {
            if let timeObserver { player.removeTimeObserver(timeObserver) }
            timeObserver = nil
        }
    }

    private func togglePlayback() {
        if playing {
            player.pause()
        } else {
            if duration > 0, player.currentTime() >= item.duration { player.seek(to: .zero) }
            player.play()
        }
    }

    private func seek(to seconds: Double) {
        position = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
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
            .background { MediaKeys(onStep: step, onClose: { dismiss() }) }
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
