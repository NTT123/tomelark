import AVFoundation
import Foundation
import Testing

@testable import Tomelark

/// Loads a small novel that is only there for the tests. The narrator can read it, whatever language it speaks.
let loader = NovelLoader(address: smallNovel(), copies: temporaryFolder())

private func smallNovel() -> URL {
    var files: [String: String] = [:]
    for chapter in 1...3 {
        let paragraphs = (1...6).map { paragraph in
            (1...3).map {
                "This is sentence \($0) of paragraph \(paragraph), and it is long enough to stand alone in chapter \(chapter)."
            }
            .joined(separator: " ")
        }
        files["small/0\(chapter).md"] = "# Chapter \(chapter)\n\n" + paragraphs.joined(separator: "\n\n")
    }
    files["index.json"] = """
        [{"folder": "small", "title": "A Small Novel", "language": "\(Narrator.info?.language ?? "en-US")", "complete": true,
          "chapters": ["Chapter 1", "Chapter 2", "Chapter 3"]}]
        """
    return try! folder(with: files)
}

/// A new folder with these files in it.
func folder(with files: [String: String]) throws -> URL {
    let folder = temporaryFolder()
    for (path, text) in files {
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }
    return folder
}

func temporaryFolder() -> URL {
    let folder = scratch.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

/// Holds all of them, and goes away when the tests are over.
private let scratch: URL = {
    atexit { try? FileManager.default.removeItem(at: scratch) }
    return FileManager.default.temporaryDirectory.appending(
        path: "tomelark-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
}()

/// A voice that says nothing, for so many seconds a sentence.
func silentAudio(_ seconds: Double) -> SpeechAudio {
    SpeechAudio(
        folder: temporaryFolder(), narrator: { _, _, _ in throw URLError(.cancelled) },
        systemVoice: { _, _, file in
            let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
            let count = AVAudioFrameCount(seconds * 24000)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
            buffer.frameLength = count
            try AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)
        })
}

/// Every letter must be spoken exactly once, and no sentence may be endless.
func checkSegments(_ paragraphs: [String]) {
    let segments = TextSegmenter.segments(title: "Chapter 1", paragraphs: paragraphs)
    func letters(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }
    for (i, p) in paragraphs.enumerated() {
        let mine = segments.filter { $0.paragraph == i }
        #expect(
            letters(mine.map(\.speech).joined()) == letters(p.precomposedStringWithCanonicalMapping), "paragraph \(i)")
        #expect(mine.map { letters((p as NSString).substring(with: $0.range)) }.joined() == letters(p))
    }
    #expect(segments.allSatisfy { $0.speech.count <= TextSegmenter.longest + 20 && !$0.speech.isEmpty })
}

/// Waits until something is `done`, and fails if that takes too long. GitHub's machines can be ten times as slow as a Mac.
@MainActor func wait(_ what: Comment, atMost seconds: Double = 30, until done: () -> Bool) async throws {
    let end = Date().addingTimeInterval(seconds)
    while !done() {
        guard Date() < end else {
            Issue.record(what)
            return
        }
        try await Task.sleep(for: .milliseconds(50))
    }
}
