import AVFoundation
import CoreML

/// The app's own voice, which speaks on the phone itself. `SpeechAudio` asks it for sentences, `VoiceEngine` makes their
/// sound, and this decides which sentence comes next, how much the phone may work, and when the voice is in memory.
actor Narrator {
    static let shared = Narrator()

    /// About the voice in this copy of the app.
    nonisolated static let found = Result {
        guard let url = file("voice", "json") else { throw Failure.noVoice }
        let missing = VoiceEngine.Part.allCases.filter {
            file($0.rawValue, "mlmodelc") ?? file($0.rawValue, "mlpackage") == nil
        }
        guard missing.isEmpty else { throw Failure.incomplete }
        return try JSONDecoder().decode(VoiceEngine.Info.self, from: Data(contentsOf: url))
    }
    /// The same, or nil if there is no voice, or none that fits this version of the app.
    nonisolated static var info: VoiceEngine.Info? { try? found.get() }

    nonisolated static let tokenizer: Tokenizer? = info.map {
        let words = file("pronunciations", "txt").flatMap(Pronunciations.init)
        return Tokenizer(letters: $0.letters, sounds: $0.sounds, words: words)
    }

    /// Whose recordings and code are in the voice.
    nonisolated static let credits: String? = file("CREDITS", "txt").flatMap {
        try? String(contentsOf: $0, encoding: .utf8)
    }

    enum Failure: Error { case noVoice, incomplete, noFile }

    nonisolated static func engine(
        neuralEngine: Bool = true, note: @escaping @Sendable (String) -> Void = { EventLog.shared.add($0) }
    ) throws -> VoiceEngine {
        guard let info, let tokenizer else { throw Failure.noVoice }
        return VoiceEngine(info: info, tokenizer: tokenizer, modelFile: model, neuralEngine: neuralEngine, note: note)
    }

    // MARK: One sentence after another

    private let neuralEngine: Bool
    private var engine: VoiceEngine?
    private var unloading: Task<Void, Never>?
    private var busy = false
    private var waiting: [(later: Bool, go: CheckedContinuation<Void, Never>)] = []

    /// iOS stops an app in the background that uses more than 80% of a CPU core for a minute. This keeps well below, in
    /// case the CPU has to do the work.
    private let cpuShare = 0.5
    private var restUntil = Date.distantPast
    private nonisolated static var cpuTime: Double { Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9 }

    /// - Parameter neuralEngine: whether it may be used. Otherwise the CPU does all the work.
    init(neuralEngine: Bool = true) { self.neuralEngine = neuralEngine }

    /// Loads the voice before it is needed.
    func getReady() async {
        guard let engine = try? loadedEngine() else { return }
        await engine.getReady()
        unloadSoon()
    }

    /// Writes the sound of a sentence to a file.
    /// - Parameter later: it isn't needed right now: other sentences go first, and the phone may rest before it.
    func render(_ text: String, to file: URL, later: Bool) async throws {
        await takeTurn(later: later)
        while later, restUntil > Date() {
            endTurn()  // what is urgent doesn't wait for the rest
            try await Task.sleep(for: .seconds(max(0.01, restUntil.timeIntervalSinceNow)))
            await takeTurn(later: later)
        }
        defer { endTurn() }
        try Task.checkCancellation()
        // The same sentence may have been needed at once while this one was waiting.
        if FileManager.default.fileExists(atPath: file.path) { return }
        let engine = try loadedEngine()
        let start = Date()
        let cpuBefore = Self.cpuTime
        let samples = try await engine.speak(text)
        try Self.write(samples, to: file)
        let work = Date().timeIntervalSince(start)
        let cpu = Self.cpuTime - cpuBefore
        restUntil = Date().addingTimeInterval(cpu / cpuShare - work)
        await log(engine, audio: Double(samples.count) / VoiceEngine.sampleRate, work: work, cpu: cpu)
        unloadSoon()
    }

    private func takeTurn(later: Bool) async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { go in
            // What is urgent goes before the first one that can wait.
            let place = later ? waiting.count : waiting.firstIndex { $0.later } ?? waiting.count
            waiting.insert((later, go), at: place)
        }
    }

    private func endTurn() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().go.resume() }
    }

    private func loadedEngine() throws -> VoiceEngine {
        let engine = try self.engine ?? Self.engine(neuralEngine: neuralEngine)
        self.engine = engine
        return engine
    }

    /// The models take up memory while loaded, and load again in a fraction of a second.
    private func unloadSoon() {
        unloading?.cancel()
        unloading = Task {
            guard (try? await Task.sleep(for: .seconds(60))) != nil else { return }
            engine = nil
        }
    }

    // MARK: Files

    /// In the app, Xcode has compiled the models. On the Mac, `swift run` and the tests compile them from the project
    /// folder and keep the result.
    @Sendable private nonisolated static func model(_ part: VoiceEngine.Part) throws -> URL {
        if let url = file(part.rawValue, "mlmodelc") { return url }
        let name = "voice-\(info?.version ?? 0)-\(part.rawValue).mlmodelc"
        let compiled = FileManager.default.temporaryDirectory.appending(path: name)
        if !FileManager.default.fileExists(atPath: compiled.path), let source = file(part.rawValue, "mlpackage") {
            _ = try? FileManager.default.moveItem(at: MLModel.compileModel(at: source), to: compiled)
        }
        return compiled
    }

    /// A file from App/Voice/Model.
    private nonisolated static func file(_ name: String, _ kind: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: kind) { return url }
        #if os(macOS)
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Model/\(name).\(kind)")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        #endif
        return nil
    }

    /// Plain 16-bit sound, about 3 MB a minute, which needs no work to write or to play.
    private static func write(_ samples: [Float], to file: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: VoiceEngine.sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        ]
        let draft = Disk.draft(of: file)
        do {  // the file is complete when `sound` goes away
            let sound = try AVAudioFile(forWriting: draft, settings: settings)
            let count = AVAudioFrameCount(samples.count)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: sound.processingFormat, frameCapacity: count) else {
                throw Failure.noFile
            }
            buffer.frameLength = count
            samples.withUnsafeBufferPointer {
                buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count)
            }
            try sound.write(from: buffer)
        }
        try Disk.move(draft, to: file)
    }

    // MARK: Event log

    private var total = (sentences: 0, audio: 0.0, work: 0.0, cpu: 0.0)

    /// Now and then, a line about how fast the voice is.
    private func log(_ engine: VoiceEngine, audio: Double, work: Double, cpu: Double) async {
        total = (total.sentences + 1, total.audio + audio, total.work + work, total.cpu + cpu)
        guard total.sentences == 1 || total.sentences % 20 == 0 else { return }
        let tally = await engine.tally
        func seconds(_ x: Double) -> String { String(format: "%.2f s", x) }
        EventLog.shared.add(
            "voice: \(total.sentences) sentences, \(Int(total.audio)) s of sound in \(seconds(total.work)) "
                + "(text \(seconds(tally.text)), spectrogram \(seconds(tally.mel)), sound \(seconds(tally.sound))), "
                + "CPU time \(seconds(total.cpu)), \(Int(total.audio / max(total.work, 0.001))) times faster than speech, "
                + "Neural Engine did \(tally.onNeuralEngine) of \(tally.runs) runs")
    }
}
