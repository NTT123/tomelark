import AVFoundation
import Foundation
import Testing

@testable import Tomelark

/// The player with a small novel, without sound. One after another, so that they don't disturb each other.
@MainActor @Suite(.serialized) struct PlayerTests {
    private func player(_ audio: SpeechAudio = SpeechAudio(folder: temporaryFolder()), narrator: Bool = false) -> Player
    {
        let player = Player(audio: audio, loader: loader)
        player.queue.isMuted = true
        player.usesNarrator = narrator
        return player
    }

    private var novel: Novel { get async throws { try #require(try await loader.novels().first) } }

    @Test func playsHighlightsPausesAndGoesOn() async throws {
        let novel = try await novel
        let player = self.player()
        defer { player.stop() }
        player.rate = 1.5
        var chapters: [Int] = []
        var sentences: [Int] = []
        player.onProgress = { [unowned player] _, chapter, _, _ in
            chapters.append(chapter.number)
            sentences.append(player.segmentIndex)
        }
        player.play(novel, novel.chapters[0])
        try await wait("starts to play") { player.status == .playing && player.queue.currentTime().seconds > 0.1 }
        #expect(player.queue.rate == 1.5 && sentences.first == 0)
        try await wait("goes on to the next sentence") { player.segmentIndex >= 2 }

        player.pause()
        try await Task.sleep(for: .milliseconds(200))
        let frozen = player.queue.currentTime()
        try await Task.sleep(for: .milliseconds(400))
        #expect(player.status == .paused && player.queue.currentTime() == frozen)
        player.rate = 2.5
        #expect(player.queue.rate == 0, "a new speed must not start it while paused")
        player.resume()
        #expect(player.queue.rate == 2.5)

        player.jump(to: try #require(player.track?.segments.count) - 1)
        try await wait("goes on to chapter 2 by itself") {
            player.track?.chapter.ref.number == 2 && player.status == .playing
        }
        #expect(player.track?.chapter.previous == novel.chapters[0] && chapters.last == 2)
        try await wait("works ahead") { player.queue.items().count >= 6 }
        player.changeChapter(-1)
        try await wait("goes back a chapter") { player.track?.chapter.ref.number == 1 && player.status == .playing }
        player.stop()
        #expect(player.status == .idle && player.queue.items().isEmpty)
    }

    @Test func endsAfterTheLastSentence() async throws {
        let novel = try await novel
        let player = self.player()
        defer { player.stop() }
        player.rate = 2.5
        player.play(novel, try #require(novel.chapters.last), paragraph: 9999)
        try await wait("starts") { player.status == .playing }
        player.jump(to: 9999)
        try await wait("ends") { player.status == .finished }
        player.resume()
        try await wait("starts the chapter again") { player.status == .playing && player.segmentIndex == 0 }
    }

    /// Closing the app in the middle of a paragraph and opening it again must go on from the same sentence.
    @Test func continuesFromTheSameSentenceAfterRestart() async throws {
        let novel = try await novel
        let file = temporaryFolder().appending(path: "library.json")
        func app() -> (Library, Player) {
            let library = Library(file: file)
            let player = self.player()
            player.onProgress = { library.record($0, $1, paragraph: $2, offset: $3) }
            return (library, player)
        }
        var (library, player) = app()
        player.play(novel, novel.chapters[0])
        try await wait("starts") { player.status == .playing }
        let segments = try #require(player.track?.segments)
        let index = try #require(segments.indices.dropFirst(5).first { segments[$0].range.location > 0 })
        player.jump(to: index)
        try await wait("gets to sentence \(index)") { player.status == .playing }
        player.stop()
        library.save()

        (library, player) = app()
        defer { player.stop() }
        let place = try #require(library.progress(novel))
        player.play(novel, place.chapter, paragraph: place.paragraph, offset: place.offset)
        try await wait("goes on listening") { player.status == .playing }
        #expect(player.segmentIndex == index)

        // Moving within the sentence, as the lock screen can ask for, must not start it again.
        try await wait("is reading") { player.queue.currentTime().seconds > 0.5 }
        let item = player.queue.currentItem
        player.seek(toSeconds: player.elapsedSeconds + 0.3)
        #expect(player.status == .playing && player.queue.currentItem === item && player.queue.rate > 0)
        try await Task.sleep(for: .milliseconds(300))
        #expect(player.queue.currentTime().seconds > 0.7)
    }

    /// "Playing" must always mean that sound is coming out, however fast the listener skips around.
    @Test func neverSilentAfterJumping() async throws {
        let novel = try await novel
        let player = self.player()
        defer { player.stop() }
        player.rate = 1.5
        player.play(novel, novel.chapters[0])
        try await wait("starts") { player.status == .playing }
        for jump in 0..<12 {
            for _ in 0..<Int.random(in: 1...3) {
                player.jump(to: Int.random(in: 0..<12))
                if Bool.random() {
                    player.pause()
                    player.resume()
                }
                try await Task.sleep(for: .milliseconds(Int.random(in: 0...60)))
            }
            try await wait("jump \(jump): says it is playing, but there is no sound") {
                player.status == .playing && player.queue.rate == 1.5 && player.queue.currentTime().seconds > 0.15
            }
        }
    }

    /// Without space on the phone no voice can write a file. Then it stops, instead of racing through the whole novel.
    @Test func stopsWhenNoSoundCanBeMade() async throws {
        let novel = try await novel
        let full = CocoaError(.fileWriteOutOfSpace)
        let audio = SpeechAudio(
            folder: temporaryFolder(), narrator: { _, _, _ in throw full }, systemVoice: { _, _, _ in throw full })
        for usesNarrator in [false, true] {
            let player = self.player(audio, narrator: usesNarrator)
            defer { player.stop() }
            player.play(novel, novel.chapters[0])
            try await wait("says that there is a problem") {
                if case .failed = player.status { true } else { false }
            }
            #expect(player.track?.chapter.ref.number == 1 && player.segmentIndex == 0)
        }
    }

    /// Old sound is deleted at the end of a chapter. Whoever jumps just then still gets a whole chapter made ahead.
    @Test(.enabled(if: Narrator.info != nil, "the voice isn't there, see README.md")) func worksAheadAfterAJump()
        async throws
    {
        let novel = try await novel
        let folder = temporaryFolder()
        for n in 1...12_000 {  // to look through so many files takes a while
            FileManager.default.createFile(atPath: folder.appending(path: "\(n).caf").path, contents: nil)
        }
        let silence = try await silentAudio(30).file(for: "", voice: .system("en-US"))
        let made = Made()
        let audio = SpeechAudio(
            folder: folder,
            narrator: { text, file, _ in
                await made.add(text)
                try? FileManager.default.copyItem(at: silence, to: file)
            })
        let player = self.player(audio, narrator: true)
        defer { player.stop() }
        player.play(novel, novel.chapters[0], paragraph: 5)
        // On a slow Mac, the next chapter may already follow in the queue.
        try await wait("has the end of the chapter in the queue") { player.queue.items().count >= 3 }
        try await Task.sleep(for: .milliseconds(10))
        player.jump(to: 0)
        player.pause()
        let sentences = try #require(player.track).segments.map { SpokenText.from($0.speech, language: novel.language) }
        try await wait("makes the whole chapter") { made.texts.isSuperset(of: sentences) }
    }

    /// What the narrator was asked for.
    @MainActor private final class Made {
        private(set) var texts: Set<String> = []
        func add(_ text: String) { texts.insert(text) }
    }

    /// The narrator makes a whole chapter without a gap, pausing doesn't stop it, and listening goes on into the next one.
    @Test(.enabled(if: Narrator.info != nil, "the voice isn't there, see README.md")) func narratorReadsAWholeChapter()
        async throws
    {
        let novel = try await novel
        let folder = temporaryFolder()
        let player = self.player(
            SpeechAudio(folder: folder, systemVoice: { _, _, _ in throw URLError(.cancelled) }), narrator: true)
        defer { player.stop() }
        player.rate = 2
        player.getReady(for: novel)
        player.play(novel, novel.chapters[0])
        // The very first time, the Mac has to prepare the voice, while it is busy with the other tests.
        try await wait("starts", atMost: 120) { player.status == .playing && player.queue.currentTime().seconds > 0.1 }
        var silence = 0.0
        try await wait("plays", atMost: 60) {
            if player.status != .playing { silence += 0.05 }
            return player.segmentIndex >= 3
        }
        player.pause()
        try await wait("makes the whole chapter while paused", atMost: 100) { player.readyPart == 1 }
        #expect(player.status == .paused && player.queue.rate == 0)
        player.resume()
        player.jump(to: try #require(player.track?.segments.count) - 1)
        try await wait("goes on to chapter 2") {
            if player.status != .playing { silence += 0.05 }
            return player.track?.chapter.ref.number == 2 && player.segmentIndex >= 1 && player.status == .playing
        }
        #expect(silence < 0.5)

        // Another voice reads on from the same sentence.
        player.pause()
        let place = player.segmentIndex
        player.usesNarrator = false
        #expect(player.status == .paused && player.segmentIndex == place && player.queue.items().isEmpty)
    }
}

/// What can go wrong while somebody listens. The voice is silent here, and quick.
@MainActor @Suite(.serialized) struct PlayerTroubleTests {
    let folder: URL
    let copies = temporaryFolder()
    let novels: [Novel]
    let loader: NovelLoader
    let player: Player

    /// Two novels with three chapters of ten sentences. The second chapter of the second novel is missing.
    init() async throws {
        var files: [String: String] = [:]
        for chapter in 1...3 {
            let text = (1...9).map { "This is sentence \($0), and it is long enough to stand alone here." }
            for novel in ["a", "b"] { files["\(novel)/0\(chapter).md"] = text.joined(separator: "\n\n") }
        }
        files["b/02.md"] = nil
        files["index.json"] = """
            [{"folder": "a", "title": "A", "language": "fr", "chapters": ["One", "Two", "Three"]},
             {"folder": "b", "title": "B", "language": "fr", "chapters": ["One", "Two", "Three"]}]
            """
        folder = try TomelarkTests.folder(with: files)
        loader = NovelLoader(address: folder, copies: copies)
        novels = try await loader.novels()
        player = Player(audio: silentAudio(0.3), loader: loader)
        player.rate = 1
    }

    private func isPlaying(_ novel: Int, chapter: Int, from sentence: Int = 0) -> Bool {
        player.status == .playing && player.novel == novels[novel] && player.track?.chapter.ref.number == chapter
            && player.segmentIndex >= sentence
    }
    private var hasFailed: Bool { if case .failed = player.status { true } else { false } }

    /// The new novel can't be loaded. The old one must not go on under its name, or its place would be lost.
    @Test func keepsThePlaceOfAnotherNovel() async throws {
        defer { player.stop() }
        var places: [String] = []
        player.onProgress = { novel, chapter, paragraph, _ in
            places.append("\(novel.title) \(chapter.url.pathComponents.suffix(2).joined(separator: "/")) \(paragraph)")
        }
        player.play(novels[0], novels[0].chapters[0])
        try await wait("plays the first novel") { isPlaying(0, chapter: 1, from: 2) }
        player.play(novels[1], novels[1].chapters[1], paragraph: 6)
        try await wait("says that the chapter is missing") { hasFailed }
        #expect(player.chapter == novels[1].chapters[1] && player.track == nil)
        try FileManager.default.copyItem(
            at: folder.appending(path: "b/01.md"), to: folder.appending(path: "b/02.md"))
        player.resume()
        try await wait("tries again, at the same place") { isPlaying(1, chapter: 2, from: 7) }
        #expect(places.allSatisfy { $0.hasPrefix("A a/") || $0.hasPrefix("B b/02.md") })
        #expect(places.first { $0.hasPrefix("B") } == "B b/02.md 6")
    }

    @Test func goesPastAMissingChapter() async throws {
        defer { player.stop() }
        player.play(novels[1], novels[1].chapters[0], paragraph: 8)
        try await wait("says that the next chapter is missing") { hasFailed }
        #expect(player.chapter?.number == 2)
        player.skipSentence(1)
        #expect(hasFailed)  // the missing chapter has no next sentence
        player.changeChapter(1)
        try await wait("goes past it") { isPlaying(1, chapter: 3) }
        player.changeChapter(-1)
        try await wait("doesn't find it on the way back either") { hasFailed }
        player.changeChapter(-1)
        try await wait("is back in the first chapter") { isPlaying(1, chapter: 1) }
    }

    /// Whoever presses "next" by mistake gets back to the same sentence.
    @Test func findsTheWayBack() async throws {
        defer { player.stop() }
        var places: [String] = []
        player.onProgress = { [unowned player] _, chapter, _, _ in
            places.append("\(chapter.number), \(player.segmentIndex)")
        }
        player.play(novels[0], novels[0].chapters[1], paragraph: 4)
        try await wait("plays") { isPlaying(0, chapter: 2) }
        for (step, place) in [(1, "3, 0"), (-1, "2, 5"), (-1, "2, 0")] {
            places = []
            player.changeChapter(step)
            try await wait("is in the other chapter") { !places.isEmpty && player.status == .playing }
            #expect(places.first == place)
        }
    }

    /// The chapter is in memory, so jumping needs no connection.
    @Test func jumpsWithoutAConnection() async throws {
        defer { player.stop() }
        player.play(novels[0], novels[0].chapters[2])
        try await wait("plays") { isPlaying(0, chapter: 3) }
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.removeItem(at: copies)
        player.jump(to: 6)
        try await wait("jumps") { isPlaying(0, chapter: 3, from: 6) }
    }

    /// The last chapter was the end of the novel when it was loaded, but it isn't any more.
    @Test func learnsOfNewChapters() async throws {
        defer { player.stop() }
        var shorter = novels[0]
        shorter.chapters.removeLast()
        player.play(shorter, shorter.chapters[1])
        try await wait("plays the last chapter") { player.status == .playing }
        #expect(player.track?.chapter.next == nil)
        player.play(novels[0], novels[0].chapters[1], paragraph: 8)
        try await wait("goes on into the new one") { isPlaying(0, chapter: 3) }
    }

    /// Whoever writes a novel changes a sentence, reloads, and goes on listening.
    @Test func readsTheNewText() async throws {
        defer { player.stop() }
        player.play(novels[0], novels[0].chapters[0], paragraph: 3)
        try await wait("plays") { isPlaying(0, chapter: 1, from: 4) }
        player.pause()
        let place = player.segmentIndex
        let file = folder.appending(path: "a/01.md")
        try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "long", with: "new")
            .write(to: file, atomically: true, encoding: .utf8)
        _ = try await loader.novels(refresh: true)
        player.forgetText()
        #expect(player.status == .paused && player.track == nil && player.chapter == novels[0].chapters[0])
        player.resume()
        try await wait("goes on") { isPlaying(0, chapter: 1, from: place) }
        #expect(player.segmentIndex == place && player.segment?.speech.contains("it is new enough") == true)
    }

    /// Moving the slider on the lock screen doesn't start the sound.
    @Test func staysPaused() async throws {
        defer { player.stop() }
        var pauses = 0
        player.onPause = { pauses += 1 }
        player.play(novels[0], novels[0].chapters[0])
        try await wait("plays") { isPlaying(0, chapter: 1) }
        #expect(pauses == 0)
        player.pause()
        #expect(pauses == 1)
        player.seek(toSeconds: player.chapterSeconds * 0.8)
        let place = player.segmentIndex
        try await Task.sleep(for: .milliseconds(400))
        #expect(player.status == .paused && player.queue.rate == 0 && player.segmentIndex == place && place > 3)
        player.resume()
        try await wait("goes on from there") { isPlaying(0, chapter: 1, from: place) }
    }

    @Test func goesOnAfterACall() async throws {
        defer { player.stop() }
        player.play(novels[0], novels[0].chapters[0])
        player.interruptionBegan()  // while the chapter is still loading
        #expect(player.status == .paused)
        player.interruptionBegan()  // an alarm during the call
        player.interruptionEnded(shouldResume: true)
        try await wait("goes on") { isPlaying(0, chapter: 1) }

        player.interruptionBegan()
        player.interruptionEnded(shouldResume: false)
        #expect(player.status == .paused)
        player.resume()
        player.interruptionBegan()
        player.pause()  // the listener doesn't want it to go on
        player.interruptionEnded(shouldResume: true)
        #expect(player.status == .paused)
    }

    /// iOS can restart its sound service. Then everything has to be made anew.
    @Test func goesOnWithNewSound() async throws {
        defer { player.stop() }
        player.play(novels[0], novels[0].chapters[0], paragraph: 2)
        try await wait("plays") { isPlaying(0, chapter: 1, from: 3) }
        let old = player.queue
        player.soundServiceRestarted()
        try await wait("goes on") { isPlaying(0, chapter: 1, from: 4) }
        #expect(player.queue !== old && old.items().isEmpty)
    }
}
