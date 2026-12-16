import AVKit
import MediaPlayer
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

/// A reader can contain several clips. Leave Escape to AVKit while any
/// one of them is presenting, just as for a full-screen WebKit element.
struct VideoFullScreenKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// AVKit temporarily covers the inline view during system full screen.
/// SwiftUI also calls onDisappear then, but the clip should keep playing.
@MainActor @Observable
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

/// AVKit owns playback controls for Catalyst and the Inbox.
private struct PlayerView: UIViewControllerRepresentable {
    let player: AVPlayer?
    let presentation: VideoPresentation

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.delegate = presentation
        controller.view.accessibilityIdentifier = "inline-video"
        controller.player = player
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.exitsFullScreenWhenPlaybackEnds = false
        context.coordinator.hideControlsWhenPlaybackStarts(in: controller)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player {
            controller.player = player
            context.coordinator.hideControlsWhenPlaybackStarts(in: controller)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(presentation: presentation) }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.stopObserving()
        controller.player = nil
    }

    /// AVKit keeps its controls up for over three seconds after Play. In a small
    /// inline box they cover the picture for half of a short clip, and a tap meant
    /// to clear them lands on Pause. A tap still brings them back.
    @MainActor final class Coordinator {
        private let presentation: VideoPresentation
        private var observation: NSKeyValueObservation?
        private var wasPaused = true

        init(presentation: VideoPresentation) { self.presentation = presentation }

        func hideControlsWhenPlaybackStarts(in controller: AVPlayerViewController) {
            stopObserving()
            guard !Platform.isMac, let player = controller.player else { return }
            wasPaused = player.timeControlStatus == .paused
            observation = player.observe(\.timeControlStatus) { [weak self, weak controller] _, _ in
                Task { @MainActor in
                    guard let self, let controller else { return }
                    self.statusChanged(in: controller)
                }
            }
        }

        func stopObserving() { observation = nil }

        private func statusChanged(in controller: AVPlayerViewController) {
            switch controller.player?.timeControlStatus {
            case .paused:
                wasPaused = true
            case .playing where wasPaused:
                wasPaused = false
                guard !presentation.isFullScreen, !UIAccessibility.isVoiceOverRunning else { return }
                controller.showsPlaybackControls = false
                controller.showsPlaybackControls = true
            default:
                break
            }
        }
    }
}

/// An inline player at the panel's width, with a button to go full screen.
struct InlineVideo: View {
    enum Layout {
        case reader, markdown, gallery, tile

        var usesInlineControls: Bool { !Platform.isMac && (self == .reader || self == .markdown) }
    }

    let url: URL
    let layout: Layout
    let label: String
    var preparedPlayer: AVPlayer?
    var onLoadFailure: (() -> Void)?
    @State private var player: AVPlayer?
    @State private var presentation = VideoPresentation()
    @State private var inlinePresentation = InlineVideoPresentation()
    @State private var ready = false

    var body: some View {
        VStack(spacing: 0) {
            if layout.usesInlineControls {
                sized(InlineVideoSurface(player: player, presentation: inlinePresentation)
                    .frame(maxWidth: .infinity)
                    .accessibilityElement()
                    .accessibilityLabel(videoLabel)
                    .accessibilityIdentifier("inline-video-surface"))
                if inlinePresentation.isPictureInPictureActive {
                    Label("Playing in Picture in Picture", systemImage: "pip")
                        .font(.ui(.subheadline))
                        .foregroundStyle(.white)
                        .frame(height: 44)
                } else if let player, let item = player.currentItem {
                    PlaybackBar(player: player, item: item, presentation: inlinePresentation)
                        .disabled(!ready)
                }
            } else {
                sized(PlayerView(player: player, presentation: presentation).frame(maxWidth: .infinity))
                    .accessibilityLabel(videoLabel)
            }
        }
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: layout == .reader ? 0 : 12))
        .background {
            if let item = player?.currentItem {
                Color.clear.onReceive(item.publisher(for: \.status)) { status in
                    ready = status == .readyToPlay
                    if status == .failed { onLoadFailure?() }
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
            if !isFullScreen && !inlinePresentation.isPictureInPictureActive { player?.pause() }
        }
        .preference(key: VideoFullScreenKey.self, value: isFullScreen)
    }

    private var isFullScreen: Bool { presentation.isFullScreen || inlinePresentation.isFullScreen }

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

/// Present AVKit only when going full screen. The inline layer and native
/// player use the same AVPlayer, including when the viewer seeks or changes speed.
@MainActor @Observable
private final class InlineVideoPresentation: NSObject, @MainActor AVPlayerViewControllerDelegate, @MainActor AVPictureInPictureControllerDelegate {
    weak var host: InlineVideoSurface.Controller?
    private var fullScreen: AVPlayerViewController?
    private var pictureInPicture: AVPictureInPictureController?
    private var pictureInPictureObservation: NSKeyValueObservation?
    private(set) var isFullScreen = false
    private(set) var canStartPictureInPicture = false
    private(set) var isPictureInPictureActive = false

    func connectPictureInPicture(to layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let controller = AVPictureInPictureController(playerLayer: layer) else { return }
        pictureInPicture = controller
        controller.delegate = self
        pictureInPictureObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
            let possible = controller.isPictureInPicturePossible
            Task { @MainActor [weak self] in self?.canStartPictureInPicture = possible }
        }
    }

    func startPictureInPicture() {
        guard let pictureInPicture, pictureInPicture.isPictureInPicturePossible else { return }
        pictureInPicture.startPictureInPicture()
    }

    func expand(player: AVPlayer) {
        guard let host, host.viewIfLoaded?.window != nil, !isFullScreen, !isPictureInPictureActive else { return }
        let controller = AVPlayerViewController()
        controller.delegate = self
        controller.player = player
        controller.exitsFullScreenWhenPlaybackEnds = false
        fullScreen = controller
        isFullScreen = true
        host.present(controller, animated: true)
    }

    func playerViewController(_ controller: AVPlayerViewController,
                              willEndFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator) {
        let player = controller.player
        let rate = player?.rate ?? 0
        coordinator.animate(alongsideTransition: nil) { [weak self, weak controller] context in
            guard let self, !context.isCancelled else { return }
            self.isFullScreen = false
            if !self.isPictureInPictureActive {
                controller?.player = nil
                self.fullScreen = nil
            }
            if rate > 0, player?.timeControlStatus == .paused { player?.rate = rate }
        }
    }

    func playerViewControllerWillStartPictureInPicture(_ controller: AVPlayerViewController) {
        isPictureInPictureActive = true
    }

    func playerViewController(_ controller: AVPlayerViewController, failedToStartPictureInPictureWithError error: Error) {
        isPictureInPictureActive = false
    }

    func playerViewControllerDidStopPictureInPicture(_ controller: AVPlayerViewController) {
        isPictureInPictureActive = false
        if !isFullScreen { fullScreen = nil }
    }

    func playerViewController(_ controller: AVPlayerViewController,
                              restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        if controller.presentingViewController != nil {
            completion(true)
        } else if let host, host.viewIfLoaded?.window != nil {
            isFullScreen = true
            host.present(controller, animated: true) { completion(true) }
        } else {
            completion(false)
        }
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        isPictureInPictureActive = true
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        isPictureInPictureActive = false
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        isPictureInPictureActive = false
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        completion(host?.viewIfLoaded?.window != nil)
    }
}

private struct InlineVideoSurface: UIViewControllerRepresentable {
    let player: AVPlayer?
    let presentation: InlineVideoPresentation

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        presentation.host = controller
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        let layer = controller.surface.playerLayer
        if layer.player !== player {
            layer.player = player
            if player != nil { presentation.connectPictureInPicture(to: layer) }
        }
    }

    final class Controller: UIViewController {
        let surface = Surface()
        override func loadView() { view = surface }
    }

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

/// The touch reader's transport stays visible before, during, and after playback.
private struct PlaybackBar: View {
    let player: AVPlayer
    let item: AVPlayerItem
    let presentation: InlineVideoPresentation
    @State private var playing = false
    @State private var muted = false
    @State private var position: Double = 0
    @State private var duration: Double = 0
    @State private var speed: Float = 1
    @State private var scrubbing = false
    @State private var showsPlaybackOptions = false
    @State private var timeObserver: Any?

    var body: some View {
        HStack(spacing: 4) {
            control(playing ? "Pause" : "Play", icon: playing ? "pause.fill" : "play.fill", action: togglePlayback)

            Text(Duration.seconds(position).formatted(.time(pattern: .minuteSecond)))
                .font(.ui(.caption).monospacedDigit())
                .accessibilityHidden(true)
            Slider(value: Binding(get: { min(position, duration) }, set: seek),
                   in: 0...(duration > 0 ? duration : 1), onEditingChanged: { scrubbing = $0 })
                .disabled(duration == 0)
                .accessibilityLabel("Playback position")
                .accessibilityValue("\(Int(position)) of \(Int(duration)) seconds")

            control(muted ? "Unmute" : "Mute", icon: muted ? "speaker.slash.fill" : "speaker.wave.2.fill") {
                player.isMuted.toggle()
            }
            control("Playback options", icon: "ellipsis.circle") { showsPlaybackOptions = true }
                .popover(isPresented: $showsPlaybackOptions) {
                    playbackOptions
                        .presentationCompactAdaptation(.popover)
                }
            control("Enter video full screen", icon: "arrow.up.left.and.arrow.down.right") {
                presentation.expand(player: player)
            }
            .accessibilityIdentifier("video-enter-full-screen")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 4)
        .onReceive(player.publisher(for: \.timeControlStatus)) { playing = $0 != .paused }
        .onReceive(player.publisher(for: \.isMuted)) { muted = $0 }
        .onReceive(player.publisher(for: \.defaultRate)) { speed = $0 }
        .onReceive(item.publisher(for: \.duration)) { duration = $0.seconds.isFinite ? max(0, $0.seconds) : 0 }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.timeJumpedNotification, object: item)) { _ in
            readPosition(player.currentTime())
        }
        .onAppear {
            readPosition(player.currentTime())
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { time in
                readPosition(time)
            }
        }
        .onDisappear {
            if let timeObserver { player.removeTimeObserver(timeObserver) }
            timeObserver = nil
        }
    }

    private var playbackOptions: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                control("Back 10 seconds", icon: "gobackward.10") { seek(to: max(0, position - 10)) }
                control("Forward 10 seconds", icon: "goforward.10") { seek(to: min(duration, position + 10)) }
                Spacer()
                AirPlayButton().frame(width: 44, height: 44)
                if presentation.canStartPictureInPicture {
                    control("Picture in Picture", icon: "pip.enter") {
                        showsPlaybackOptions = false
                        presentation.startPictureInPicture()
                    }
                }
            }
            Picker("Playback speed", selection: Binding(get: { speed }, set: setSpeed)) {
                ForEach(AVPlaybackSpeed.systemDefaultSpeeds, id: \.rate) { speed in
                    Text(speed.localizedNumericName).tag(speed.rate)
                }
            }
            .pickerStyle(.segmented)
            HStack {
                Image(systemName: "speaker.wave.2").accessibilityHidden(true)
                SystemVolumeSlider().frame(height: 44)
            }
        }
        .padding(12)
        .frame(width: 254)
        .preferredColorScheme(.dark)
    }

    private func control(_ label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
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

    private func setSpeed(_ rate: Float) {
        player.defaultRate = rate
        if playing { player.rate = rate }
    }

    private func readPosition(_ time: CMTime) {
        if !scrubbing, time.seconds.isFinite { position = max(0, time.seconds) }
    }
}

private struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = .white
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {}
}

private struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let volume = MPVolumeView()
        volume.showsRouteButton = false
        return volume
    }

    func updateUIView(_ volume: MPVolumeView, context: Context) {}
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
