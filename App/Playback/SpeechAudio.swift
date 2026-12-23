import Foundation

/// Who reads a novel.
enum Voice: Hashable, Sendable {
    /// The app's own voice, see `Narrator`.
    case narrator
    /// The iPhone's voice for a language such as "en-US", see `SystemVoice`.
    case system(String)

    /// The narrator reads novels in its own language, and the iPhone's voices read all others.
    init(for language: String) {
        let own = Narrator.info.map { Locale.Language(identifier: $0.language).languageCode }
        self = own == Locale.Language(identifier: language).languageCode ? .narrator : .system(language)
    }
}

/// Gives the player the sound of a sentence as a file: one that it kept, or a new one from `Narrator` or `SystemVoice`.
actor SpeechAudio {
    static let shared = SpeechAudio()

    /// Writes the sound of a text to a file.
    /// - Parameter later: it isn't needed right now, so others go first.
    typealias NarratorRender = @Sendable (_ text: String, _ file: URL, _ later: Bool) async throws -> Void
    typealias SystemRender = @Sendable (_ text: String, _ language: String, _ file: URL) async throws -> Void

    private let folder: URL
    private let renderWithNarrator: NarratorRender
    private let renderWithSystemVoice: SystemRender

    /// The files being made. Whoever asks for the same one waits for it too.
    private var running: [Job: Task<Void, Error>] = [:]
    /// Something urgent is a job of its own, so that it never waits in line with what is only needed later.
    private struct Job: Hashable {
        var file: URL
        var later: Bool
    }

    init(
        folder: URL = Disk.folder("Speech"),
        narrator: @escaping NarratorRender = { try await Narrator.shared.render($0, to: $1, later: $2) },
        systemVoice: @escaping SystemRender = { try await SystemVoice.render($0, in: $1, to: $2) }
    ) {
        self.folder = folder
        renderWithNarrator = narrator
        renderWithSystemVoice = systemVoice
    }

    /// The sound of one sentence. What the narrator can't read, the iPhone's voice reads.
    /// - Parameter later: it isn't needed right now.
    func file(for text: String, voice: Voice, later: Bool = false) async throws -> URL {
        guard voice == .narrator else { return try await make(text, voice, later: false) }
        let language = Narrator.info?.language ?? "en-US"
        do {
            return try await make(SpokenText.from(text, language: language), .narrator, later: later)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            EventLog.shared.add("the iPhone's voice has to read a sentence: \(error)")
            return try await make(text, .system(language), later: false)
        }
    }

    private func make(_ text: String, _ voice: Voice, later: Bool) async throws -> URL {
        let speaker: String
        switch voice {
        case .narrator: speaker = "narrator \(Narrator.info?.version ?? 0)"
        case .system(let language): speaker = await SystemVoice.voice(language)?.identifier ?? language
        }
        let file = folder.appending(path: Disk.key(speaker + "|" + text) + ".caf")
        if FileManager.default.fileExists(atPath: file.path) {
            Disk.touch(file)
            return file
        }
        let job = Job(file: file, later: later)
        let task =
            running[job]
            ?? Task { [renderWithNarrator, renderWithSystemVoice] in
                switch voice {
                case .narrator: try await renderWithNarrator(text, file, later)
                case .system(let language): try await renderWithSystemVoice(text, language, file)
                }
            }
        running[job] = task
        defer { running[job] = nil }
        try await task.value
        return file
    }

    /// Keeps 400 MB, more than two hours of the narrator's sound, and deletes what wasn't used for the longest time.
    func trimCache() { Disk.trim(folder, to: 400_000_000) }
}
