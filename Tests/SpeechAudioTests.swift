import AVFoundation
import Foundation
import Testing

@testable import Tomelark

@Suite struct SpeechAudioTests {
    /// Sentences are made once, for each voice.
    @Test func keepsWhatItHasMade() async throws {
        let folder = temporaryFolder()
        let calls = Calls()
        let audio = SpeechAudio(
            folder: folder, narrator: { _, file, _ in try calls.write("n", file) },
            systemVoice: { _, l, file in try calls.write(l, file) })
        let first = try await audio.file(for: "One.", voice: .system("en-US"))
        #expect(try await audio.file(for: "One.", voice: .system("en-US")) == first)
        #expect(try await audio.file(for: "One.", voice: .system("en-GB")) != first)
        #expect(try await audio.file(for: "One.", voice: .narrator) != first)
        #expect(calls.list == ["en-US", "en-GB", "n"])
    }

    /// What the listener needs now must not wait in line with what is made for later.
    @Test func urgentSentencesDoNotWaitForLaterOnes() async throws {
        let audio = SpeechAudio(
            folder: temporaryFolder(),
            narrator: { _, file, later in
                if later { try await Task.sleep(for: .seconds(60)) }
                try Data().write(to: file)
            }, systemVoice: { _, _, _ in throw URLError(.cancelled) })
        let prefetch = Task { try await audio.file(for: "One.", voice: .narrator, later: true) }
        defer { prefetch.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        let start = Date()
        _ = try await audio.file(for: "One.", voice: .narrator)
        #expect(Date().timeIntervalSince(start) < 30)
    }

    /// A change in `SpokenText` must be heard at once, not only when the old files are gone.
    @Test func keepsSentencesAsTheyAreSpoken() async throws {
        let calls = Calls()
        let audio = SpeechAudio(
            folder: temporaryFolder(), narrator: { text, file, _ in try calls.write(text, file) },
            systemVoice: { _, _, _ in throw URLError(.cancelled) })
        let short = try await audio.file(for: "Dr. Tully", voice: .narrator)
        #expect(try await audio.file(for: "Doctor Tully", voice: .narrator) == short && calls.list == ["Doctor Tully"])
    }

    @Test func iPhoneReadsWhatTheNarratorCannot() async throws {
        let calls = Calls()
        let audio = SpeechAudio(
            folder: temporaryFolder(), narrator: { _, _, _ in throw VoiceEngine.Failure.nothingToSay },
            systemVoice: { _, l, file in try calls.write(l, file) })
        _ = try await audio.file(for: "天地", voice: .narrator)
        #expect(calls.list.count == 1)
    }

    @Test func iPhoneVoiceMakesAFile() async throws {
        let file = try await SpeechAudio(folder: temporaryFolder()).file(
            for: "It was late, and the last boat had left.", voice: .system("en-US"))
        let seconds = try await AVURLAsset(url: file).load(.duration).seconds
        #expect(seconds > 1.5 && seconds < 8)
        let voices = await MainActor.run { ["en", "en-US", "xx", "fr"].map { SystemVoice.voice($0)?.language } }
        #expect(voices[0]?.hasPrefix("en-") == true && voices[1] == "en-US" && voices[2] != nil)
        #expect(voices[3]?.hasPrefix("fr-") == true)
    }

    /// The system can tell of new voices while the main thread is waiting for the list of all voices. Then it waits itself,
    /// until everybody has heard of them. On macOS 26 the app hung because of that.
    @MainActor @Test func hearsOfNewVoicesWithoutTheMainThread() {
        _ = SystemVoice.voice("en-US")
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            NotificationCenter.default.post(name: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil)
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 20) == .success)
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        var list: [String] { lock.withLock { names } }
        func write(_ name: String, _ file: URL) throws {
            lock.withLock { names.append(name) }
            try Data(name.utf8).write(to: file)
        }
    }
}
