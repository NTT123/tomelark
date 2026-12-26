import AVFoundation
import Foundation
import Testing

@testable import Tomelark

private let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/voice")
private func floats(_ name: String) throws -> [Float] {
    try Data(contentsOf: examples.appending(path: "\(name).f32")).withUnsafeBytes {
        Array($0.bindMemory(to: Float.self))
    }
}

/// The calculations against numbers written by the training code (`training/export.py`).
@Suite(.enabled(if: Narrator.info != nil, "the voice isn't there, see README.md")) struct VoiceEngineTests {
    private struct Example: Decodable { var text: String, ids: [Int] }

    /// The voice only understands the numbers it was trained on, so the app must turn text into exactly the same ones.
    @Test func textBecomesTheSameTokens() throws {
        let tokenizer = try #require(Narrator.tokenizer)
        let list = try JSONDecoder().decode(
            [Example].self, from: Data(contentsOf: examples.appending(path: "texts.json")))
        #expect(list.count >= 200)
        for example in list { #expect(tokenizer.encode(example.text) == example.ids, "\(example.text)") }
    }

    /// On both the CPU and the Neural Engine. 0.1 is what Vocos itself is off by.
    @Test(arguments: [false, true]) func calculatesTheSameSound(neuralEngine: Bool) async throws {
        let engine = try Narrator.engine(neuralEngine: neuralEngine, note: { print($0) })
        let text = try String(contentsOf: examples.appending(path: "text.txt"), encoding: .utf8)
        let ids = try #require(Narrator.tokenizer).encode(text)
        let (lengthNoise, melNoise) = try (floats("lengthNoise"), floats("melNoise"))
        let lengths = try floats("lengths").map { Int($0) }
        let (truth, sound) = try (floats("mel"), floats("samples"))
        for turn in 0..<200 {
            let before = await engine.tally
            let read = try await engine.vectorsAndLengths(ids, lengthNoise)
            let mel = try await engine.spectrogram(read.vectors, lengths, melNoise)
            let ours = try await engine.samples(mel, frames: lengths.reduce(0, +))
            let after = await engine.tally
            // Until the Neural Engine is prepared, the CPU does some of the work.
            if neuralEngine, after.onNeuralEngine - before.onNeuralEngine < after.runs - before.runs {
                try #require(turn < 199)
                try await Task.sleep(for: .milliseconds(200))
                continue
            }
            #expect(neuralEngine || after.onNeuralEngine == 0)
            // Half precision rounds a few of the lengths the other way, by one frame: a hundredth of a second.
            #expect(read.lengths.count == lengths.count)
            let moved = zip(read.lengths, lengths).dropLast().filter { $0 != $1 }
            #expect(moved.count < lengths.count / 10 && moved.allSatisfy { abs($0.0 - $0.1) == 1 }, "\(moved)")
            let row = mel.strides[1].intValue
            let off =
                mel.withUnsafeBufferPointer(ofType: Float16.self) { p in
                    truth.indices.map { abs(Float(p[$0 / 100 * row + $0 % 100]) - truth[$0]) }.reduce(0, +)
                } / Float(truth.count)
            #expect(off < (neuralEngine ? 0.005 : 0.02), "\(off)")
            #expect(ours.count == sound.count && loudness(ours, sound) < 0.1)
            break
        }
    }

    /// Mean difference in loudness, in natural logarithms, over short stretches.
    private func loudness(_ a: [Float], _ b: [Float]) -> Float {
        func levels(_ x: [Float]) -> [Float] {
            stride(from: 0, to: x.count - 480, by: 480).map {
                log(x[$0..<($0 + 480)].map { $0 * $0 }.reduce(1e-5, +)) / 2
            }
        }
        return zip(levels(a), levels(b)).map { abs($0 - $1) }.reduce(0, +) / Float(a.count / 480)
    }

    @Test func speaksAtASensiblePaceAndLoudness() async throws {
        let engine = try Narrator.engine(neuralEngine: false)
        let novel = try #require(try await loader.novels().first { Voice(for: $0.language) == .narrator })
        let track = Track(try await loader.chapter(novel.chapters[0], of: novel))
        let text = try #require(track.segments.first { $0.speech.count > 80 }).speech
        let sound = try await engine.speak(text)
        let pace = Double(text.count) * VoiceEngine.sampleRate / Double(sound.count)
        #expect(pace > 9 && pace < 22, "\(pace) letters a second")
        let loud = (sound.map { $0 * $0 }.reduce(0, +) / Float(sound.count)).squareRoot()
        #expect(loud > 0.02 && loud < 0.4 && sound.allSatisfy { $0.isFinite && abs($0) < 2 }, "\(loud)")
        #expect(try await engine.speak(text) == sound)  // the same sentence always sounds the same
        // Longer than the largest model, so it is made in parts.
        let long = Array(repeating: text, count: 1 + 900 / text.count).joined(separator: ", ")
        #expect(Double(try await engine.speak(long).count) / VoiceEngine.sampleRate > 30)
        await #expect(throws: VoiceEngine.Failure.self) { try await engine.speak("天地") }
    }

    @Test func makesFilesAhead() async throws {
        let folder = temporaryFolder()
        let audio = SpeechAudio(folder: folder, systemVoice: { _, _, _ in throw URLError(.cancelled) })
        let text = try String(contentsOf: examples.appending(path: "text.txt"), encoding: .utf8)
        let file = try await audio.file(for: text, voice: .narrator, later: true)
        #expect(try await AVURLAsset(url: file).load(.duration).seconds > 1.5)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)  // no leftovers
    }

    /// Otherwise the phone gets hot, and iOS may stop the app while it is locked. What is needed now doesn't rest.
    @Test func restsAfterEverySentenceThatCanWait() async throws {
        let narrator = Narrator(neuralEngine: false)
        let folder = temporaryFolder()
        let text = try String(contentsOf: examples.appending(path: "text.txt"), encoding: .utf8)
        /// Has four sentences made, all asked for at once. -> seconds
        func time(later: Bool) async throws -> Double {
            let start = Date()
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<4 {
                    let file = folder.appending(path: "\(UUID().uuidString).caf")
                    group.addTask { try await narrator.render(text, to: file, later: later) }
                }
                try await group.waitForAll()
            }
            return Date().timeIntervalSince(start)
        }
        _ = try await time(later: false)  // loads the voice
        let before = try await time(later: false)
        try await Task.sleep(for: .seconds(before))  // long enough for the rest after these
        let slowly = try await time(later: true)
        let after = try await time(later: false)
        #expect(slowly > 1.4 * min(before, after), "\(before) and \(after) s at once, \(slowly) s for later")
    }
}
