import Foundation
import Testing

@testable import Tomelark

@Suite struct NovelLoaderTests {
    /// Every file that `novels/index.json` promises is there, and every letter of it is spoken exactly once.
    @Test func novelsOfThisProjectAreComplete() async throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let loader = NovelLoader(address: project.appending(path: "novels/"), copies: temporaryFolder())
        let novels = try await loader.novels()
        #expect(!novels.isEmpty && Set(novels.map(\.id)).count == novels.count)
        for novel in novels {
            #expect(!novel.title.isEmpty && !novel.chapters.isEmpty)
            if let cover = novel.cover { #expect(FileManager.default.fileExists(atPath: cover.path)) }
            for ref in novel.chapters {
                let chapter = try await loader.chapter(ref, of: novel)
                #expect(!chapter.paragraphs.isEmpty, "\(ref.title)")
                #expect(chapter.previous?.number == (ref.number > 1 ? ref.number - 1 : nil))
                #expect(chapter.next?.number == (ref.number < novel.chapters.count ? ref.number + 1 : nil))
                checkSegments(chapter.paragraphs)
            }
        }
    }

    @Test(arguments: [
        ("https://a.org/novels", "https://a.org/novels/"), (" a.org/my%20novels/\n", "https://a.org/my%20novels/"),
        ("https://a.org/novels/index.json", "https://a.org/novels/"), ("file:///Users/me/n", "file:///Users/me/n/"),
        ("/Users/me/my novels", "file:///Users/me/my%20novels/"),
        ("https://github.com/you/novels?tab=readme-ov-file", "https://raw.githubusercontent.com/you/novels/HEAD/"),
        ("www.GitHub.com/you/novels.git", "https://raw.githubusercontent.com/you/novels/HEAD/"),
        ("github.com/you/app/tree/main/our%20novels/", "https://raw.githubusercontent.com/you/app/main/our%20novels/"),
        ("https://github.com/you/app/blob/main/a/index.json", "https://raw.githubusercontent.com/you/app/main/a/"),
        ("  ", nil), ("my novels", nil), ("novels", nil), ("git@github.com:you/novels.git", nil),
    ]) func findsTheFolder(typed: String, folder: String?) {
        #expect(NovelLoader.folder(typed)?.absoluteString == folder)
    }

    @Test func loadsItsOwnNovelsByDefault() { #expect(NovelLoader.folder(NovelLoader.defaultAddress) != nil) }

    // MARK: Mistakes in a folder of one's own

    @Test(arguments: [
        (#"[{"folder": "a" "title": "A"}]"#, "line 1, column"),
        (#"[{"folder": "a", "title": "A", "language": "fr", "chapters": []}, {}]"#, #"Novel 2 has no "folder""#),
        (#"[{"folder": 1}]"#, #"Novel 1: look at "folder""#), ("{}", "between [ and ]"),
        (#"[{"folder": "a", "title": "A", "language": "English", "chapters": []}]"#, "“English” isn't the code"),
    ]) func saysWhatIsWrongWithTheList(index: String, message: String) async throws {
        let loader = NovelLoader(address: try folder(with: ["index.json": index]), copies: temporaryFolder())
        await #expect { try await loader.novels() } throws: { $0.localizedDescription.contains(message) }
    }

    @Test func saysWhatIsWrongWithTheFiles() async throws {
        let list = #"[{"folder": "a", "title": "A", "language": "fr", "chapters": ["One", "Two", "Three"]}]"#
        let folder = try folder(with: ["index.json": list, "a/03.md": "# Three"])
        try Data("Caf\u{E9}".unicodeScalars.map { UInt8($0.value) }).write(to: folder.appending(path: "a/02.md"))
        let loader = NovelLoader(address: folder, copies: temporaryFolder())
        let novel = try await loader.novels()[0]
        func chapter(_ number: Int) async throws -> Chapter {
            try await loader.chapter(novel.chapters[number - 1], of: novel)
        }
        await #expect { try await chapter(1) } throws: { $0.localizedDescription.hasSuffix("/a/01.md") }
        await #expect { try await chapter(2) } throws: { $0.localizedDescription.contains("02.md. Save it as UTF-8") }
        // An empty chapter is no mistake: its title is read, and then the next one.
        #expect(try await chapter(3).paragraphs.isEmpty)

        var none = novel
        none.chapters = []
        await #expect { try await loader.open(none) } throws: { $0.localizedDescription.contains("no chapters") }
        try Data([UInt8(ascii: "["), 0xE9]).write(to: folder.appending(path: "index.json"))
        let second = NovelLoader(address: folder, copies: temporaryFolder())
        await #expect { try await second.novels() } throws: { $0.localizedDescription.contains("index.json. Save it") }
        try FileManager.default.removeItem(at: folder)
        let third = NovelLoader(address: folder, copies: temporaryFolder())
        await #expect { try await third.novels() } throws: {
            $0.localizedDescription.contains("no file index.json in \(folder.path)")
        }
    }

    // MARK: Copies on the phone

    /// A copy is used for an hour, after that only without a connection. Refreshing looks at once.
    @Test func keepsCopies() async throws {
        let list = #"[{"folder": "a", "title": "A", "language": "en-US", "chapters": ["One"]}]"#
        let folder = try folder(with: ["index.json": list, "a/01.md": "# One\n\nOld."])
        let file = folder.appending(path: "a/01.md")
        let loader = NovelLoader(address: folder, copies: temporaryFolder())
        let novel = try await loader.novels()[0]
        func paragraphs() async throws -> [String] { try await loader.chapter(novel.chapters[0], of: novel).paragraphs }
        #expect(try await paragraphs() == ["Old."])
        try "# One\n\nNew.".write(to: file, atomically: true, encoding: .utf8)
        #expect(try await paragraphs() == ["Old."])
        _ = try await loader.novels(refresh: true)
        #expect(try await paragraphs() == ["New."])
        try FileManager.default.removeItem(at: file)
        _ = try await loader.novels(refresh: true)
        #expect(try await paragraphs() == ["New."])
    }

    @Test func loadsAheadForAJourney() async throws {
        let list = #"[{"folder": "a", "title": "A", "language": "en-US", "chapters": ["One", "Two", "Three"]}]"#
        let folder = try folder(with: ["index.json": list, "a/02.md": "# Two\n\nText.", "a/03.md": "# Three\n\nText."])
        let loader = NovelLoader(address: folder, copies: temporaryFolder())
        let novel = try await loader.novels()[0]
        await loader.loadAhead(from: novel.chapters[0], of: novel)
        try FileManager.default.removeItem(at: folder)
        for ref in novel.chapters.dropFirst() {
            #expect(try await loader.chapter(ref, of: novel).paragraphs == ["Text."])
        }
    }

    // MARK: Websites

    @Test func readsAWebsiteWithAPageForEveryChapter() async throws {
        let folder = try folder(with: [
            "all.html": "<a href=\"n.html\">A Novel</a> <a href=\"m.html\">Another &amp; more</a>",
            "n.html": "<a href=\"1.html\">One</a> <a href=\"2.html\">Two</a> <a href=\"3.html\">Two</a>",
            "1.html": "<p>First.</p>", "3.html": "<p>The <i>third</i>.</p><p>End.</p>",
        ])
        let site = SmallSite(address: folder.absoluteString)
        let loader = NovelLoader(websites: [site], copies: temporaryFolder())
        let all = try await loader.list(site.shelves[0].url, from: site).novels
        #expect(all.map(\.title) == ["A Novel", "Another & more"])
        #expect(try await loader.list(site.search("more"), from: site, for: "more").novels == [all[1]])

        let novel = try await loader.open(all[0])
        #expect(novel.chapters.map(\.title) == ["One", "Two", "Two"] && Set(novel.chapters.map(\.url)).count == 3)
        // The second page is missing, which only matters to who wants to read it.
        await #expect(throws: FetchError.self) { try await loader.chapter(novel.chapters[1], of: novel) }
        let last = try await loader.chapter(novel.chapters[2], of: novel)
        #expect(last.paragraphs == ["The *third*.", "End."] && last.previous?.number == 2 && last.next == nil)

        // A newer version of the app finds a preface. The saved chapters are still the same ones.
        let preface = "<a href=\"0.html\">Preface</a>"
        let contents = folder.appending(path: "n.html")
        try (preface + String(contentsOf: contents, encoding: .utf8))
            .write(to: contents, atomically: true, encoding: .utf8)
        let newer = NovelLoader(websites: [site], copies: temporaryFolder())
        let first = try await newer.chapter(novel.chapters[0], of: novel)
        #expect(first.paragraphs == ["First."] && first.previous?.title == "Preface" && first.ref.number == 2)
        #expect(try await newer.open(novel).chapters.count == 4)
    }

    /// Copies are used for a month, but not that of a page which only says that there is a problem.
    @Test func asksAgainAfterAProblem() async throws {
        let folder = try folder(with: ["list.html": "<p>Too many visitors</p>", "1.html": ""])
        let loader = NovelLoader(websites: [SmallSite(address: folder.absoluteString)], copies: temporaryFolder())
        func write(_ text: String, _ file: String) throws {
            try text.write(to: folder.appending(path: file), atomically: true, encoding: .utf8)
        }
        let novel = Novel(url: folder.appending(path: "list.html"), title: "N", language: "en", chapters: [])
        await #expect(throws: FetchError.self) { try await loader.open(novel) }
        try write("<a href=\"1.html\">One</a>", "list.html")
        let opened = try await loader.open(novel)
        await #expect(throws: FetchError.self) { try await loader.chapter(opened.chapters[0], of: opened) }
        try write("<p>Text.</p>", "1.html")
        #expect(try await loader.chapter(opened.chapters[0], of: opened).paragraphs == ["Text."])
    }
}

@Suite struct MarkdownTests {
    @Test func readsAChapterFile() {
        let text = """
            # The title\r\n\r\nOne *line*\r\nand **another**.\r\n \t\r\n\r\nSecond &amp; last.\n\n\n* * *\n
            ## A *heading*\n\n- a rope\n- a lamp\n\n1984. That was a year.\n
                [a link](https://a.org), ![a picture](p.png)<b>5 * 3</b>\n\n---\n\n> He said \\*no\\*.
            """
        #expect(
            Markdown.paragraphs(text, title: "The title") == [
                "One *line* and *another*.", "Second & last.", "* * *", "A *heading*", "a rope", "a lamp",
                "1984. That was a year.", "a link, 5  3", "* * *", "He said no.",
            ])
    }

    @Test func readsPlainTextToo() {
        let lines = "\u{FEFF}Chapter 1\nNo sign before the title.\n\tNo empty lines."
        #expect(Markdown.paragraphs(lines, title: "Chapter 1") == ["No sign before the title.", "No empty lines."])
        let other = "---\ndate: today\n---\n\n# Something else\nText."
        #expect(Markdown.paragraphs(other, title: "Chapter 1") == ["Text."])
        #expect(Markdown.paragraphs("# Chapter 1", title: "Chapter 1") == [])
    }

    /// Lines of a poem stay lines. What stands right above a line of --- is no heading.
    @Test func keepsLines() {
        let text = "He said:\n---\nTwo<br>lines,  \nor *three*.\n\n- - -\nEnd."
        #expect(
            Markdown.paragraphs(text, title: "T") == ["He said:", "* * *", "Two\nlines,\nor *three*.", "* * *", "End."])
    }
}
