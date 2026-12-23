import CoreML

/// The app's text-to-speech model: three Core ML models, which `training/export.py` writes. `generate` in
/// `training/tts/model.py` does the same calculation in Python, and that file explains it.
///
///     Tokenizer       text                -> ids [T], one number for every letter, sound and pause
///     VoiceText       ids, noise          -> vectors [T, 128], and how many frames each token lasts
///     VoiceMel        vectors, noise      -> spectrogram [F, 100], in 8 passes that move the noise closer to speech
///     VoiceSound      spectrogram         -> magnitudes and phases [F, 1026]; this is Vocos, a vocoder
///     InverseSTFT     the magnitudes ...  -> samples, 256 for every frame
///
/// T is the number of tokens and F the number of frames. A frame is 256 samples, about a hundredth of a second, and for
/// each one the spectrogram says how loud 100 bands of frequencies are.
actor VoiceEngine {
    static let sampleRate = 24000.0
    private static let bands = 100
    private static let vectorSize = 128

    // These have to be the same as in training/tts/model.py.
    /// The most frames of silence before and after a sentence: LEAD and TAIL.
    private static let lead = 6, tail = 34
    /// The model works on this many frames at a time, so their number has to be a multiple of it.
    private static let group = 4

    /// What `voice.json` says about the voice.
    struct Info: Decodable, Sendable {
        var name: String, version: Int
        var language: String, letters: [String], sounds: [String]
        var passes: Int
        /// How much noise it starts from. More gives a livelier voice, less a steadier one.
        var temperature: Float, lengthTemperature: Float
        /// The mean and spread of log(frames + 0.5) over all tokens.
        var logLengthMean: Float, logLengthStd: Float
        /// How many tokens and frames the models take. Core ML is only fast with fixed sizes, so there are several, and
        /// a sentence takes the next larger one.
        var tokenSizes: [Int], frameSizes: [Int]
    }

    enum Failure: Error {
        case nothingToSay, tooLong
        /// The models and the app don't fit together, or a model has calculated nonsense.
        case wrongModel
    }

    let info: Info
    private let tokenizer: Tokenizer
    private let note: @Sendable (String) -> Void
    private let inverseSTFT = InverseSTFT()
    /// Every sentence starts from the same noise, so it always sounds the same.
    private lazy var noise = (
        lengths: Noise.numbers(info.tokenSizes.last!, spread: info.lengthTemperature, seed: 1),
        mel: Noise.numbers(info.frameSizes.last! * Self.bands, spread: info.temperature, seed: 2)
    )

    /// - Parameters:
    ///   - modelFile: where a compiled model is.
    ///   - neuralEngine: whether it may be used.
    ///   - note: told what is worth writing down.
    init(
        info: Info, tokenizer: Tokenizer, modelFile: @escaping @Sendable (Part) throws -> URL, neuralEngine: Bool,
        note: @escaping @Sendable (String) -> Void
    ) {
        self.info = info
        self.tokenizer = tokenizer
        self.modelFile = modelFile
        mayUseNeuralEngine = neuralEngine
        self.note = note
    }

    // MARK: From text to sound

    /// 24 kHz samples for one sentence, in which numbers and short forms are written out.
    func speak(_ sentence: String) throws -> [Float] {
        let ids = tokenizer.encode(sentence)
        guard ids.count > 2 else { throw Failure.nothingToSay }
        do {
            return try autoreleasepool { try speak(ids) }
        } catch Failure.tooLong {
            // In two parts, cut at a comma or a space near the middle
            let middle = sentence.index(sentence.startIndex, offsetBy: sentence.count / 2)
            let rest = sentence[middle...]
            guard let cut = rest.firstIndex(of: ",") ?? rest.firstIndex(of: " ") else { throw Failure.tooLong }
            return try speak(String(sentence[..<cut])) + speak(String(sentence[cut...]))
        }
    }

    private func speak(_ ids: [Int]) throws -> [Float] {
        let start = Date()
        let (vectors, lengths) = try vectorsAndLengths(ids, noise.lengths)
        let textDone = Date()
        let mel = try spectrogram(vectors, lengths, noise.mel)
        let melDone = Date()
        let samples = try samples(mel, frames: lengths.reduce(0, +))
        tally.text += textDone.timeIntervalSince(start)
        tally.mel += melDone.timeIntervalSince(textDone)
        tally.sound += Date().timeIntervalSince(melDone)
        return samples
    }

    /// VoiceText: a vector for every token, and how many frames it lasts.
    func vectorsAndLengths(_ ids: [Int], _ noise: [Float]) throws -> (vectors: MLMultiArray, lengths: [Int]) {
        guard let size = info.tokenSizes.first(where: { $0 >= ids.count }) else { throw Failure.tooLong }
        let inputs = [
            "ids": try numbers([1, size], ids),
            "mask": try mask(ids.count, size),
            "noise": try array([1, size]) { p in for i in ids.indices { p[i] = Float16(noise[i]) } },
        ]
        let outputs = try run(Model(part: .text, size: size), inputs)
        var lengths = try outputs[1].withUnsafeBufferPointer(ofType: Float16.self) { p in
            try ids.indices.map { i in
                let frames = exp(Float(p[i]) * info.logLengthStd + info.logLengthMean) - 0.5
                guard frames < 10_000 else { throw Failure.wrongModel }  // also if it is no number
                return max(1, Int(frames.rounded(.toNearestOrEven)))
            }
        }
        let last = lengths.count - 1
        lengths[0] = min(lengths[0], Self.lead)
        lengths[last] = min(lengths[last], Self.tail)
        let over = lengths.reduce(0, +) % Self.group
        if over > 0 { lengths[last] += Self.group - over }
        return (outputs[0], lengths)
    }

    /// VoiceMel, several times: noise becomes a spectrogram, [1, size, 100].
    func spectrogram(_ vectors: MLMultiArray, _ lengths: [Int], _ noise: [Float]) throws -> MLMultiArray {
        let frames = lengths.reduce(0, +)
        guard let size = info.frameSizes.first(where: { $0 >= frames }) else { throw Failure.tooLong }
        // Every frame gets the vector of its token ...
        let stride = vectors.strides[1].intValue
        let text = try array([1, size, Self.vectorSize]) { p in
            vectors.withUnsafeBufferPointer(ofType: Float16.self) { v in
                var to = p.baseAddress!
                for (token, length) in lengths.enumerated() {
                    for _ in 0..<length {
                        to.update(from: v.baseAddress! + token * stride, count: Self.vectorSize)
                        to += Self.vectorSize
                    }
                }
            }
        }
        // ... and where in that token it is, as `spread` in training/tts/model.py has it.
        let place = try array([1, size, 4]) { p in
            var at = 0
            for length in lengths {
                for i in 0..<length {
                    p[at] = (Float16(i) + 0.5) / Float16(length)
                    p[at + 1] = min(Float16(i) / 10, 3)
                    p[at + 2] = min(Float16(length - 1 - i) / 10, 3)
                    p[at + 3] = Float16(log(Float(length)) / 3)
                    at += 4
                }
            }
        }
        var mel = try array([1, size, Self.bands]) { p in
            for i in 0..<(frames * Self.bands) { p[i] = Float16(noise[i]) }
        }
        let mask = try mask(frames, size)
        for pass in 0..<info.passes {
            let which = try array([1, info.passes]) { $0[pass] = 1 }
            let inputs = ["mel": mel, "text": text, "place": place, "mask": mask, "pass": which]
            mel = try run(Model(part: .mel, size: size), inputs)[0]
        }
        return mel
    }

    /// VoiceSound, and the inverse Fourier transform.
    func samples(_ mel: MLMultiArray, frames: Int) throws -> [Float] {
        guard let size = info.frameSizes.first(where: { $0 >= frames }) else { throw Failure.tooLong }
        let stride = mel.strides[1].intValue
        let input = try array([1, size, Self.bands]) { p in
            mel.withUnsafeBufferPointer(ofType: Float16.self) { m in
                for t in 0..<frames {
                    (p.baseAddress! + t * Self.bands).update(from: m.baseAddress! + t * stride, count: Self.bands)
                }
            }
        }
        let inputs = ["mel": input, "mask": try mask(frames, size)]
        let spectrum = try run(Model(part: .sound, size: size), inputs)[0]
        let samples = inverseSTFT.samples(spectrum, frames: frames)
        madeSound(Double(samples.count) / Self.sampleRate)
        return samples
    }

    // MARK: Running a model
    //
    // The Neural Engine is about ten times as fast as the CPU and doesn't warm the phone. But iOS has to prepare each
    // model for it once after an installation. That takes up to 18 seconds, and no other model loads meanwhile. So:
    //
    // 1. The CPU makes the first two minutes of sound, and nobody has to wait in silence.
    // 2. Then every model that was needed is loaded for the Neural Engine, one after another in the background.
    // 3. The Neural Engine rounds in its own way. So the first answer of each model is compared with the CPU's, and if
    //    it is too far off, the CPU keeps that model.
    // 4. If iOS refuses the Neural Engine, the CPU takes over for a minute.
    //
    // iOS keeps what it has prepared. When the app is opened again, models that passed the comparison load at once.

    /// The three networks, by their file names.
    enum Part: String, CaseIterable {
        case text = "VoiceText"
        case mel = "VoiceMel"
        case sound = "VoiceSound"

        fileprivate var outputs: [String] {
            switch self {
            case .text: ["vectors", "lengths"]
            case .mel: ["next"]
            case .sound: ["spectrum"]
            }
        }
    }
    /// A network for one size of input.
    private struct Model: Hashable {
        var part: Part, size: Int
        var name: String { "\(part.rawValue) \(size)" }
    }

    /// Seconds spent on the three parts, and how many of all runs the Neural Engine did.
    struct Tally: Sendable { var text = 0.0, mel = 0.0, sound = 0.0, runs = 0, onNeuralEngine = 0 }
    private(set) var tally = Tally()

    private let modelFile: @Sendable (Part) throws -> URL
    private let mayUseNeuralEngine: Bool
    private var cpuModels: [Model: MLModel] = [:]
    private var neuralEngineModels: [Model: MLModel] = [:]
    private var refusedUntil = Date.distantPast

    /// On the Neural Engine if it is ready and allowed, otherwise on the CPU.
    private func run(_ model: Model, _ inputs: [String: MLMultiArray]) throws -> [MLMultiArray] {
        let input = try MLDictionaryFeatureProvider(dictionary: inputs)
        tally.runs += 1
        guard mayUseNeuralEngine, Date() > refusedUntil else { return try runOnCPU(model, input) }
        guard let fast = neuralEngineModels[model] else {
            request(model)
            return try runOnCPU(model, input)
        }
        do {
            let outputs = try predict(fast, model.part, input)
            if !trusted.contains(model.name) {
                let sure = try runOnCPU(model, input)
                let off = zip(outputs, sure).map(Self.difference).max() ?? .infinity
                note("Neural Engine, \(model.name): \(String(format: "%.2f%%", 100 * off)) off from the CPU")
                guard off < 0.03 else {
                    neuralEngineModels[model] = nil  // `request` won't load it again
                    return sure
                }
                trusted.insert(model.name)
            }
            cpuModels[model] = nil
            tally.onNeuralEngine += 1
            return outputs
        } catch {
            refused(error)
            return try runOnCPU(model, input)
        }
    }

    private func runOnCPU(_ model: Model, _ input: MLFeatureProvider) throws -> [MLMultiArray] {
        try predict(loadedForCPU(model), model.part, input)
    }

    private func loadedForCPU(_ model: Model) throws -> MLModel {
        if let loaded = cpuModels[model] { return loaded }
        let loaded = try MLModel(contentsOf: modelFile(model.part), configuration: Self.configuration(model, .cpuOnly))
        cpuModels[model] = loaded
        return loaded
    }

    private func predict(_ loaded: MLModel, _ part: Part, _ input: MLFeatureProvider) throws -> [MLMultiArray] {
        let output = try loaded.prediction(from: input)
        return try part.outputs.map { name in
            guard let value = output.featureValue(for: name)?.multiArrayValue else { throw Failure.wrongModel }
            return value
        }
    }

    private func refused(_ error: Error) {
        note("Neural Engine refused, using the CPU for a minute: \(error.localizedDescription)")
        refusedUntil = Date().addingTimeInterval(60)
    }

    /// Each file holds its network for several sizes, as Core ML functions that share their numbers. This needs iOS 18.
    private static func configuration(_ model: Model, _ units: MLComputeUnits) -> MLModelConfiguration {
        let configuration = MLModelConfiguration()
        configuration.functionName = "n\(model.size)"
        configuration.computeUnits = units
        return configuration
    }

    // MARK: Preparing the Neural Engine

    /// Seconds of sound that the CPU makes before the Neural Engine is prepared.
    private let headStart = 120.0
    private var secondsMade = 0.0
    /// The models that were asked for, and those of them that wait until then.
    private var requested: Set<Model> = []
    private var postponed: [Model] = []
    private var loading: Task<Void, Never>?

    /// The models that gave the right answers since the app was installed. They need no comparison any more. If one is
    /// slow to load, iOS has thrown away what it had prepared, and all start again.
    private lazy var trusted = Self.savedTrust { didSet { Self.savedTrust = trusted } }
    private static let installation = Bundle.main.bundlePath + ProcessInfo.processInfo.operatingSystemVersionString
    private static var savedTrust: Set<String> {
        get {
            let list = UserDefaults.standard.stringArray(forKey: "trustedModels") ?? []
            return list.first == installation ? Set(list.dropFirst()) : []
        }
        set { UserDefaults.standard.set([installation] + newValue.sorted(), forKey: "trustedModels") }
    }

    /// Loads the models for sentences of a usual length, about ten seconds, and for the next longer and shorter ones, so
    /// that the first sentence doesn't have to wait.
    func getReady() {
        guard mayUseNeuralEngine else { return }
        func usual(_ part: Part, _ sizes: [Int], _ count: Int, _ step: Int) -> Model? {
            guard let i = sizes.firstIndex(where: { $0 >= count }), sizes.indices.contains(i + step) else { return nil }
            return Model(part: part, size: sizes[i + step])
        }
        for step in [0, 1, -1] {
            // The sound comes first, because it shows soonest whether iOS has kept what it had prepared.
            let models = [
                usual(.sound, info.frameSizes, 940, step), usual(.mel, info.frameSizes, 940, step),
                usual(.text, info.tokenSizes, 190, step),
            ]
            for model in models.compactMap({ $0 }) {
                if step == 0, !trusted.contains(model.name) { _ = try? loadedForCPU(model) }
                request(model)
            }
        }
    }

    /// Has a model loaded for the Neural Engine, once, and in the order in which they are needed.
    private func request(_ model: Model) {
        if requested.insert(model).inserted { loadInTurn(model) }
    }

    private func loadInTurn(_ model: Model) {
        let before = loading
        loading = Task { [weak self] in
            await before?.value
            await self?.load(model)
        }
    }

    private func load(_ model: Model) async {
        guard secondsMade >= headStart || trusted.contains(model.name) else { return postponed.append(model) }
        let start = Date()
        do {
            let configuration = Self.configuration(model, .cpuAndNeuralEngine)
            neuralEngineModels[model] = try await MLModel.load(
                contentsOf: modelFile(model.part), configuration: configuration)
        } catch {
            requested.remove(model)
            return refused(error)
        }
        let seconds = Date().timeIntervalSince(start)
        if seconds > 1.5, trusted.contains(model.name) { trusted = [] }
        note("Neural Engine, \(model.name): ready after \(String(format: "%.1f", seconds)) s")
    }

    private func madeSound(_ seconds: Double) {
        secondsMade += seconds
        guard secondsMade >= headStart else { return }
        postponed.forEach(loadInTurn)
        postponed = []
    }

    /// The mean difference as a part of the mean size. Both are [1, rows] or [1, rows, columns].
    private static func difference(_ a: MLMultiArray, _ b: MLMultiArray) -> Double {
        let rows = a.shape[1].intValue
        let columns = a.shape.count > 2 ? a.shape[2].intValue : 1
        let strideA = a.strides[1].intValue
        let strideB = b.strides[1].intValue
        var off: Float = 0
        var all: Float = 0
        a.withUnsafeBufferPointer(ofType: Float16.self) { a in
            b.withUnsafeBufferPointer(ofType: Float16.self) { b in
                for row in 0..<rows {
                    for column in 0..<columns {
                        let x = Float(a[row * strideA + column])
                        let y = Float(b[row * strideB + column])
                        off += abs(x - y)
                        all += abs(y)
                    }
                }
            }
        }
        return off.isFinite && all > 0 ? Double(off / all) : .infinity
    }

    // MARK: Inputs for the models

    /// Ones for what counts, zeros for the rest up to the model's size.
    private func mask(_ count: Int, _ size: Int) throws -> MLMultiArray {
        try array([1, size]) { p in for i in 0..<count { p[i] = 1 } }
    }

    /// Zeros, filled in by `fill`.
    private func array(_ shape: [Int], _ fill: (UnsafeMutableBufferPointer<Float16>) -> Void) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float16)
        array.withUnsafeMutableBufferPointer(ofType: Float16.self) { p, _ in
            p.update(repeating: 0)
            fill(p)
        }
        return array
    }

    private func numbers(_ shape: [Int], _ values: [Int]) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .int32)
        array.withUnsafeMutableBufferPointer(ofType: Int32.self) { p, _ in
            p.update(repeating: 0)
            for (i, value) in values.enumerated() { p[i] = Int32(value) }
        }
        return array
    }
}

/// Random numbers with a normal distribution, the same ones every time. (SplitMix64 and the Box-Muller transform)
private enum Noise {
    static func numbers(_ count: Int, spread: Float, seed: UInt64) -> [Float] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15
        /// Between 0 and 1
        func next() -> Float {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return (Float((z ^ (z >> 31)) >> 40) + 0.5) / Float(1 << 24)
        }
        var out = [Float](repeating: 0, count: count)
        for i in stride(from: 0, to: count, by: 2) {
            let radius = spread * (-2 * log(next())).squareRoot()
            let angle = 2 * Float.pi * next()
            out[i] = radius * cos(angle)
            if i + 1 < count { out[i + 1] = radius * sin(angle) }
        }
        return out
    }
}
