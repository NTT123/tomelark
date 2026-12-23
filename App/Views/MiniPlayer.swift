import SwiftUI

/// What is being read, at the bottom of every page. A tap opens the reader there.
struct MiniPlayer: View {
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router

    var body: some View {
        if let novel = player.novel, let chapter = player.chapter {
            HStack(spacing: 12) {
                Button {
                    router.reader = ReaderTarget(novel: novel, ref: chapter, saved: library.progress(novel))
                } label: {
                    HStack(spacing: 10) {
                        CoverImage(novel: novel, width: 32)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(chapter.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            if case .failed(let message) = player.status {
                                Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
                            } else {
                                Text(novel.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                PlayButton(size: 22).frame(width: 40, height: 44)
                Button {
                    player.stop()
                } label: {
                    Image(systemName: "xmark").frame(width: 32, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Stop")
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(.bar)
            .overlay(alignment: .top) {
                GeometryReader { g in
                    Color.jade.frame(
                        width: player.isCurrent(chapter) ? g.size.width * player.fraction : 0, height: 2)
                }
                .frame(height: 2)
            }
        }
    }
}

struct PlayButton: View {
    @Environment(Player.self) private var player
    var size: CGFloat

    var body: some View {
        Button {
            player.toggle()
        } label: {
            if player.status == .loading {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: player.status == .playing ? "pause.fill" : "play.fill")
                    .font(.system(size: size)).contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.isRunning ? "Pause" : "Continue")
    }
}
