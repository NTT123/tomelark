import Foundation
import Testing

@testable import Tomelark

@MainActor @Suite struct LibraryTests {
    let file = temporaryFolder().appending(path: "library.json")
    let ref = ChapterRef(url: URL(string: "https://a.b/c/09.md")!, title: "Chapter 9", number: 9)
    var novel: Novel { Novel(url: URL(string: "https://a.b/c/")!, title: "A", language: "en-US", chapters: [ref]) }

    @Test func remembersPositionAndBookmarks() {
        let library = Library(file: file)
        library.toggleBookmark(novel)
        library.record(novel, ref, paragraph: 12)
        library.save()
        let again = Library(file: file)
        #expect(again.isBookmarked(novel))
        #expect(again.progress(novel) == ReadingProgress(chapter: ref, paragraph: 12, offset: 0))
        again.removeFromHistory(again.history[0])
        #expect(again.history.isEmpty && again.bookmarks.count == 1)
        again.toggleBookmark(novel)
        #expect(again.entries.isEmpty)
    }

    @Test func keepsTheSentence() {
        let library = Library(file: file)
        library.record(novel, ref, paragraph: 7, offset: 120)
        library.record(novel, ref, paragraph: 7)
        #expect(library.offset(novel, ref, paragraph: 7) == 120 && library.offset(novel, ref, paragraph: 8) == 0)
        library.record(novel, ref, paragraph: 8)
        #expect(library.offset(novel, ref, paragraph: 8) == 0)
    }

    /// Listening moves the place all the time, and the file can be large.
    @Test func savesPlacesNowAndThen() async throws {
        let library = Library(file: file)
        func saved() -> Int? { Library(file: file).progress(novel)?.paragraph }
        library.record(novel, ref, paragraph: 1)
        try await wait("saves the first place soon") { saved() == 1 }
        library.record(novel, ref, paragraph: 2)
        try await Task.sleep(for: .seconds(1.5))
        #expect(saved() == 1)
        library.save()  // as after a pause
        #expect(saved() == 2)
        library.record(novel, ref, paragraph: 3)
        library.toggleBookmark(novel)
        try await wait("saves a bookmark soon, and the place with it") { saved() == 3 }
    }

    @Test func learnsOfNewChapters() {
        let library = Library(file: file)
        library.toggleBookmark(novel)
        var longer = novel
        longer.chapters.append(ChapterRef(url: URL(string: "https://a.b/c/10.md")!, title: "Chapter 10", number: 10))
        library.refresh([longer])
        #expect(library.bookmarks[0].novel.chapters.count == 2)
        // Somebody who has been listening for hours only knows the old ones.
        library.record(novel, ref, paragraph: 3)
        #expect(library.bookmarks[0].novel.chapters.count == 2 && library.progress(novel)?.paragraph == 3)
    }

    /// If this fails, whoever installs the new version loses all saved novels and places. Give the new property of `Novel`,
    /// or of what is in it, a value that may be missing.
    @Test func readsTheLibraryOfVersion1() throws {
        let saved = """
            [{"novel": {"url": "https://a.b/c/", "title": "A", "author": "", "language": "en-US", "genres": [], "summary": "",
              "isComplete": true, "chapters": [{"url": "https://a.b/c/09.md", "title": "Chapter 9", "number": 9}]},
              "openedAt": 819784790.4, "bookmarkedAt": 819784790.4,
              "progress": {"chapter": {"url": "https://a.b/c/09.md", "title": "Chapter 9", "number": 9}, "paragraph": 2, "offset": 109}}]
            """
        try Data(saved.utf8).write(to: file)
        let library = Library(file: file)
        #expect(library.bookmarks.count == 1 && library.history.count == 1)
        #expect(library.progress(novel) == ReadingProgress(chapter: ref, paragraph: 2, offset: 109))
    }

    /// What can't be read is kept, not overwritten, and one bad entry doesn't take the others with it.
    @Test func keepsAnUnreadableFile() throws {
        let entry = String(
            decoding: try JSONEncoder().encode(LibraryEntry(novel: novel, openedAt: Date())), as: UTF8.self)
        for (broken, left) in [("broken", 0), ("[{\"novel\": 5}, \(entry)]", 1)] {
            let file = temporaryFolder().appending(path: "library.json")
            try broken.write(to: file, atomically: true, encoding: .utf8)
            let library = Library(file: file)
            #expect(library.history.count == left)
            library.toggleBookmark(novel)
            library.save()
            let files = try FileManager.default.contentsOfDirectory(
                at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            #expect(files.count == 2 && files.contains { (try? String(contentsOf: $0, encoding: .utf8)) == broken })
        }
    }

    /// Before the phone was unlocked for the first time, the file is there but can't be read.
    @Test func waitsUntilTheFileCanBeRead() throws {
        let library = Library(file: file)
        library.toggleBookmark(novel)
        library.save()
        func allowReading(_ allowed: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: allowed ? 0o600 : 0], ofItemAtPath: file.path)
        }
        try allowReading(false)
        let early = Library(file: file)
        early.save()
        #expect(early.entries.isEmpty)
        try allowReading(true)
        early.load()
        #expect(early.bookmarks.count == 1)
    }
}

@Suite struct EventLogTests {
    @Test func keepsOnlyTheLatest() {
        let file = temporaryFolder().appending(path: "events.txt")
        let log = EventLog(file: file, limit: 3)
        for n in 1...5 { log.add("event \(n)") }
        #expect(log.text.split(separator: "\n").map { $0.suffix(1) } == ["3", "4", "5"])
        #expect(EventLog(file: file).text == log.text)
    }
}
