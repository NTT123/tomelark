import AVFoundation

#if os(iOS)
import UIKit
#endif

/// Keeps the app running behind a locked screen while nothing can be heard. Only the iPhone needs this.
///
/// iOS suspends an app in the background about 30 seconds after its sound stops. Loading a chapter over a bad
/// connection can take longer than that, so silence is played through a gap in the audio. After a pause, iOS is asked
/// for those 30 seconds to make more audio; what is left goes on when playback does.
@MainActor
final class KeepAwake {
    #if os(iOS)
    private var task = UIBackgroundTaskIdentifier.invalid

    /// - Parameters:
    ///   - gap: the listener is waiting for sound.
    ///   - working: sound is being made, although none is playing.
    func update(gap: Bool, working: Bool) {
        if gap { silence?.play() } else { silence?.pause() }
        guard gap || working else { return end() }
        guard task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "Chapter sound") { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    private func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }

    func soundServiceRestarted() { silence = Self.makeSilence() }

    private var silence = makeSilence()

    /// One second of silence, repeated for as long as it is needed.
    private static func makeSilence() -> AVAudioPlayer? {
        let player = try? AVAudioPlayer(data: wav(samples: Data(count: 16000)))
        player?.numberOfLoops = -1
        return player
    }

    /// - Parameter samples: 8 kHz, 16-bit, one channel.
    private static func wav(samples: Data) -> Data {
        func bytes<T: FixedWidthInteger>(_ n: T) -> Data { withUnsafeBytes(of: n.littleEndian) { Data($0) } }
        var format = bytes(UInt16(1)) + bytes(UInt16(1))  // plain samples, one channel
        format += bytes(UInt32(8000)) + bytes(UInt32(16000))  // samples and bytes per second
        format += bytes(UInt16(2)) + bytes(UInt16(16))  // bytes and bits per sample
        let chunks =
            Data("WAVEfmt ".utf8) + bytes(UInt32(format.count)) + format
            + Data("data".utf8) + bytes(UInt32(samples.count)) + samples
        return Data("RIFF".utf8) + bytes(UInt32(chunks.count)) + chunks
    }
    #else
    func update(gap: Bool, working: Bool) {}
    func soundServiceRestarted() {}
    #endif
}
