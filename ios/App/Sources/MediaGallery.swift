import AVKit
import SwiftUI

/// Index of the image open full screen, for fullScreenCover(item:).
struct ViewingMedia: Identifiable {
    let index: Int
    var id: Int { index }
}

/// A muted inline player at the panel's width; the player's own controls go full screen.
struct InlineVideo: View {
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

struct FullScreenImages: View {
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
