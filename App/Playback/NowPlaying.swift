import MediaPlayer

#if os(iOS)
import UIKit
typealias PlatformImage = UIImage
#else
import AppKit
typealias PlatformImage = NSImage
#endif

/// Shows what is playing on the lock screen and in Control Center, and takes the buttons there and on headphones.
@MainActor
final class NowPlaying {
    private var artwork: MPMediaItemArtwork?
    private var artworkURL: URL?

    func connect(_ player: Player) {
        let center = MPRemoteCommandCenter.shared()
        Self.on(center.playCommand, "play", player) { p, _ in p.resume() }
        Self.on(center.pauseCommand, "pause", player) { p, _ in p.pause() }
        Self.on(center.togglePlayPauseCommand, "togglePlayPause", player) { p, _ in p.toggle() }
        Self.on(center.nextTrackCommand, "nextTrack", player) { p, _ in p.changeChapter(1) }
        Self.on(center.previousTrackCommand, "previousTrack", player) { p, _ in p.changeChapter(-1) }
        Self.on(center.changePlaybackPositionCommand, "changePlaybackPosition", player) { p, seconds in
            p.seek(toSeconds: seconds)
        }
    }

    /// The system calls this from its own threads, so go to the main actor.
    private nonisolated static func on(
        _ command: MPRemoteCommand, _ name: String, _ player: Player,
        _ run: @escaping @MainActor (Player, Double) -> Void
    ) {
        command.isEnabled = true
        command.addTarget { [weak player] event in
            EventLog.shared.add("lock screen or headphone button: \(name)")
            let seconds = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime ?? 0
            Task { @MainActor in if let player { run(player, seconds) } }
            return .success
        }
    }

    func update(_ player: Player) {
        guard let novel = player.novel, let chapter = player.chapter else { return }
        let isLoaded = player.isCurrent(chapter)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: chapter.title,
            MPMediaItemPropertyArtist: novel.title,
            MPMediaItemPropertyAlbumTitle: novel.author,
            MPMediaItemPropertyPlaybackDuration: isLoaded ? player.chapterSeconds : 0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: isLoaded ? player.elapsedSeconds : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(player.rate),
            MPNowPlayingInfoPropertyPlaybackRate: player.status == .playing ? Double(player.rate) : 0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = player.isRunning ? .playing : .paused
        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = novel.chapter(1, from: chapter) != nil
    }

    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    func loadArtwork(_ url: URL?, for player: Player) {
        guard url != artworkURL else { return }
        artworkURL = url
        artwork = nil
        guard let url else { return }
        Task { [weak self, weak player] in
            guard let (data, _) = try? await URLSession.shared.data(from: url), let image = PlatformImage(data: data),
                let self, let player, self.artworkURL == url
            else { return }
            self.artwork = Self.artwork(image)
            self.update(player)
        }
    }

    /// Built outside the main actor because the system asks for the image on a background thread.
    private nonisolated static func artwork(_ image: PlatformImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
