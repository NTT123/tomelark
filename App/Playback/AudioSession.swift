import AVFoundation
import Combine

#if os(iOS)
import UIKit
#endif

/// Tells iOS that the app plays speech, and the player about calls and headphones. The Mac needs none of this.
@MainActor
final class AudioSession {
    #if os(iOS)
    private var watchers: Set<AnyCancellable> = []

    /// Stops the sound of other apps, and lets this one go on with the phone locked.
    func activate() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            EventLog.shared.add("iOS doesn't allow sound: \(error)")
        }
    }

    /// Lets music that was playing before go on.
    func deactivate() {
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            EventLog.shared.add("the sound can't be given back: \(error)")
        }
    }

    func watch(for player: Player) {
        on(AVAudioSession.interruptionNotification) { [weak player] note in
            if let player { Self.interrupted(player, note) }
        }
        on(AVAudioSession.routeChangeNotification) { [weak player] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            EventLog.shared.add("speaker or headphones changed, reason \(reason)")
            if AVAudioSession.RouteChangeReason(rawValue: reason) == .oldDeviceUnavailable {
                player?.pause("headphones removed")
            }
        }
        on(AVAudioSession.mediaServicesWereResetNotification) { [weak player] _ in
            EventLog.shared.add("iOS restarted its sound service: \(player?.logPosition ?? "")")
            player?.soundServiceRestarted()
        }
        // For the event log only
        for (name, what) in [
            (UIApplication.didEnterBackgroundNotification, "to the background"),
            (UIApplication.willEnterForegroundNotification, "back on screen"),
            (UIApplication.didReceiveMemoryWarningNotification, "memory is short"),
            (UIApplication.willTerminateNotification, "closed"),
        ] {
            on(name) { [weak player] _ in EventLog.shared.add("\(what): \(player?.logPosition ?? "")") }
        }
    }

    private static func interrupted(_ player: Player, _ note: Notification) {
        let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let reason = (note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt).map(String.init) ?? "-"
        let began = type == AVAudioSession.InterruptionType.began.rawValue
        EventLog.shared.add("interruption \(began ? "began" : "ended"), reason \(reason), options \(options)")
        if began {
            player.interruptionBegan()
        } else {
            let options = AVAudioSession.InterruptionOptions(rawValue: options)
            player.interruptionEnded(shouldResume: options.contains(.shouldResume))
        }
    }

    private func on(_ name: Notification.Name, _ run: @escaping @MainActor (Notification) -> Void) {
        NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main)
            .sink { note in MainActor.assumeIsolated { run(note) } }
            .store(in: &watchers)
    }
    #else
    func activate() {}
    func deactivate() {}
    func watch(for player: Player) {}
    #endif
}
