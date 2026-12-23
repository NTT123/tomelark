import SwiftUI

/// The buttons below the text, and a line that shows how far the voice is. This is not a part of `ReaderView`, because the
/// line moves whenever a sentence is ready, and the long text above doesn't have to be drawn again for that.
struct ReaderControls: View {
    /// Whether the chapter on the page is the one that is read aloud.
    let listening: Bool
    let canListen: Bool
    let hasPrevious: Bool
    let hasNext: Bool
    /// Reads aloud from what is on the page.
    let listen: () -> Void
    /// Goes to the next chapter for a step of 1, to the previous one for -1.
    let move: (_ step: Int) -> Void

    @Environment(Player.self) private var player

    var body: some View {
        @Bindable var player = player
        VStack(spacing: 6) {
            if case .failed(let message) = player.status, listening {
                Text(message).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            HStack(spacing: 0) {
                Menu {
                    Picker("Speed", selection: $player.rate) {
                        ForEach(Player.rates, id: \.self) { Text(rateLabel($0)).tag($0) }
                    }
                } label: {
                    Text(rateLabel(player.rate)).font(.subheadline.weight(.semibold).monospacedDigit())
                        .frame(minWidth: 52, minHeight: 44)
                }
                .menuIndicator(.hidden)
                .accessibilityLabel("Reading speed")
                .frame(maxWidth: .infinity)
                button("backward.end.fill", "Previous chapter", enabled: hasPrevious) { move(-1) }
                button("gobackward", "Previous sentence", enabled: listening) { player.skipSentence(-1) }
                playButton
                button("goforward", "Next sentence", enabled: listening) { player.skipSentence(1) }
                button("forward.end.fill", "Next chapter", enabled: hasNext) { move(1) }
                Text(listening ? "\(Int(player.fraction * 100))%" : "")
                    .font(.caption.monospacedDigit()).opacity(0.65).frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 4)
        .overlay(alignment: .top) {
            GeometryReader { g in
                Rectangle().fill(.primary.opacity(0.12))
                // The part of the chapter whose audio is ready.
                Color.jade.opacity(0.35).frame(width: listening ? g.size.width * player.readyPart : 0)
                Color.jade.frame(width: listening ? g.size.width * player.fraction : 0)
            }
            .frame(height: 2)
        }
    }

    private var playButton: some View {
        Button {
            listening ? player.toggle() : listen()
        } label: {
            ZStack {
                Circle().fill(Color.jade)
                if listening, player.status == .loading {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Image(systemName: listening && player.status == .playing ? "pause.fill" : "play.fill")
                        .font(.title2).foregroundStyle(.white)
                }
            }
            .frame(width: 58, height: 58)
        }
        .disabled(!canListen)
        .accessibilityLabel(listening && player.isRunning ? "Pause" : "Listen")
        .frame(maxWidth: .infinity)
    }

    private func button(_ icon: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3).frame(minWidth: 40, minHeight: 44).contentShape(Rectangle())
        }
        .disabled(!enabled).opacity(enabled ? 1 : 0.3)
        .accessibilityLabel(label)
        .frame(maxWidth: .infinity)
    }
}
