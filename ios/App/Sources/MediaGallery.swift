import AVKit
import SwiftUI

/// The screenshots and recordings an agent attached: usually the result itself,
/// so the handback shows them first. Videos play inline; images scroll in a
/// strip and open full screen, where they page and zoom.
struct MediaGallery: View {
    let handback: Handback
    let client: APIClient
    @State private var viewing: Int?

    private var items: [(index: Int, media: HandbackMedia)] {
        Array((handback.media ?? []).enumerated()).map { ($0.offset, $0.element) }
    }
    private var images: [(index: Int, media: HandbackMedia)] { items.filter { $0.media.type == .image } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(items.filter { $0.media.type == .video }, id: \.index) { item in
                InlineVideo(url: client.mediaURL(handback, item.index))
                    .accessibilityLabel(item.media.name)
            }
            if !images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(images, id: \.index) { item in
                            Button { viewing = item.index } label: {
                                AsyncImage(url: client.mediaURL(handback, item.index)) { phase in
                                    if let image = phase.image {
                                        image.resizable().scaledToFit()
                                    } else if phase.error != nil {
                                        Image(systemName: "photo").foregroundStyle(Theme.tertiaryText).frame(width: 120)
                                    } else {
                                        ProgressView().frame(width: 120)
                                    }
                                }
                                .frame(height: 240)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(.separator), lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Open \(item.media.name)")
                        }
                    }
                }
            }
        }
        .fullScreenCover(item: Binding(get: { viewing.map(Viewing.init) }, set: { viewing = $0?.index })) { start in
            FullScreenImages(handback: handback, client: client, indexes: images.map(\.index), start: start.index)
        }
    }

    private struct Viewing: Identifiable {
        let index: Int
        var id: Int { index }
    }
}

/// A muted inline player at the panel's width; the player's own controls go full screen.
private struct InlineVideo: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .frame(maxWidth: .infinity)
            .frame(height: 360)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .onAppear {
                if player == nil {
                    let p = AVPlayer(url: url)
                    p.isMuted = true
                    player = p
                }
            }
            .onDisappear { player?.pause() }
    }
}

private struct FullScreenImages: View {
    let handback: Handback
    let client: APIClient
    let indexes: [Int]
    @State var start: Int
    @Environment(\.dismiss) private var dismiss

    init(handback: Handback, client: APIClient, indexes: [Int], start: Int) {
        self.handback = handback
        self.client = client
        self.indexes = indexes
        _start = State(initialValue: start)
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $start) {
                ForEach(indexes, id: \.self) { index in
                    AsyncImage(url: client.mediaURL(handback, index)) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFit()
                        } else {
                            ProgressView().tint(.white)
                        }
                    }
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: indexes.count > 1 ? .always : .never))
            .background(Color.black)
            .ignoresSafeArea(edges: .bottom)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(handback.media?[safe: start]?.name ?? "").font(.subheadline).foregroundStyle(.white)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
