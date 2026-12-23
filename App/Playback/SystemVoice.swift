import AVFoundation

/// The iPhone's own voices. What they say goes into files, so that it plays through the same queue as the narrator.
@MainActor
final class SystemVoice {
    enum Failure: Error { case noVoice, noSound }

    private static let ending = Ending()
    private static let synthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = ending
        return synthesizer
    }()
    private static var last: Task<Void, Error>?

    /// The best voice that is on the phone for a language such as "en-US" or "en", or its usual voice if it speaks no
    /// such language. Better ones can be downloaded in the iPhone's settings.
    static func voice(_ language: String) -> AVSpeechSynthesisVoice? {
        _ = newVoices  // starts to listen for them
        if let known = chosen[language] { return known }
        chosen[language] = best(for: language)
        return chosen[language]
    }

    /// The system needs almost 0.1 seconds to list its voices, so each choice is kept until there are new ones.
    private static var chosen: [String: AVSpeechSynthesisVoice] = [:]
    /// The system can tell of new voices while the main thread is waiting for the list of them, and it waits until everybody
    /// has heard of them. So this must not need the main thread at once, or both wait for each other forever.
    private static let newVoices = NotificationCenter.default.addObserver(
        forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: nil
    ) { _ in Task { @MainActor in chosen = [:] } }

    private static func best(for language: String) -> AVSpeechSynthesisVoice? {
        // "fr" is mostly spoken in France, but the system would take its voice from Canada.
        let full = Locale.Language(identifier: Locale.Language(identifier: language).maximalIdentifier)
        let usual = [full.languageCode?.identifier, full.region?.identifier].compactMap { $0 }.joined(separator: "-")
        func rank(_ voice: AVSpeechSynthesisVoice) -> (Int, Int) {
            (voice.quality.rawValue, voice.language == usual ? 1 : 0)
        }
        let better = AVSpeechSynthesisVoice.speechVoices().filter {
            ($0.language + "-").hasPrefix(language + "-") && $0.quality != .default
        }
        return better.max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: usual)
            ?? AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
    }

    /// Writes one text after another, because the system's synthesizer does one thing at a time.
    static func render(_ text: String, in language: String, to file: URL) async throws {
        let previous = last
        let task = Task {
            _ = try? await previous?.value
            try await write(text, language, to: file)
        }
        last = task
        try await task.value
    }

    private static func write(_ text: String, _ language: String, to file: URL) async throws {
        let utterance = AVSpeechUtterance(string: text)
        guard let voice = voice(language) else { throw Failure.noVoice }
        utterance.voice = voice
        let draft = Disk.draft(of: file)
        let sink = Sink(url: draft)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            sink.done = done
            ending.current = (utterance, sink)
            synthesizer.write(utterance) { sink.take($0) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) { sink.finish(Failure.noSound) }
        }
        try Disk.move(draft, to: file)
    }

    /// macOS marks the end of a sentence with an empty buffer. The iOS 27 simulator doesn't; there, only this is called.
    private final class Ending: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var job: (AVSpeechUtterance, Sink)?
        var current: (AVSpeechUtterance, Sink)? {
            get { lock.withLock { job } }
            set { lock.withLock { job = newValue } }
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            if let (expected, sink) = current, expected === utterance { sink.finish(nil) }
        }
    }

    /// Writes the pieces of sound that the synthesizer hands over on a thread of its own.
    private final class Sink: @unchecked Sendable {
        let url: URL
        var done: CheckedContinuation<Void, Error>?
        private var file: AVAudioFile?
        private let lock = NSLock()

        init(url: URL) { self.url = url }

        func take(_ buffer: AVAudioBuffer) {
            guard let pcm = buffer as? AVAudioPCMBuffer, lock.withLock({ done != nil }) else { return }
            if pcm.frameLength == 0 { return finish(nil) }
            do {
                if file == nil {
                    file = try AVAudioFile(
                        forWriting: url, settings: pcm.format.settings,
                        commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
                }
                try file?.write(from: pcm)
            } catch {
                finish(error)
            }
        }

        /// The first call counts.
        func finish(_ error: Error?) {
            lock.lock()
            let waiting = done
            done = nil
            let wrote = file != nil
            file = nil
            lock.unlock()
            if let error {
                waiting?.resume(throwing: error)
            } else if wrote {
                waiting?.resume()
            } else {
                waiting?.resume(throwing: Failure.noSound)
            }
        }
    }
}
