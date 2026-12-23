import Foundation
import Testing

@testable import Tomelark

/// The real websites, only when that is wanted, because they are not there for tests: `LIVE=1 swift test --filter LiveTests`
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LIVE"] != nil)) struct LiveTests {
    private let loader = NovelLoader(address: NovelLoader.folder(NovelLoader.defaultAddress), copies: temporaryFolder())

    @Test func novelsOfThisProject() async throws {
        let novel = try #require(try await loader.novels().first)
        #expect(try await loader.chapter(novel.chapters[9], of: novel).paragraphs.count > 5)
    }

    @Test func projectGutenberg() async throws {
        let site = Gutenberg()
        let found = try await loader.list(site.search("frankenstein shelley"), from: site, for: "frankenstein shelley")
            .novels
        let novel = try await loader.open(try #require(found.first { $0.url.lastPathComponent == "84" }))
        #expect(novel.language == "en" && novel.summary.count > 100 && !novel.genres.isEmpty)
        #expect(novel.chapters.count == 28 && novel.chapters[4].title == "Chapter 1")
        let chapter = try await loader.chapter(novel.chapters[4], of: novel)
        #expect(chapter.paragraphs[0].hasPrefix("I am by birth a Genevese") && chapter.next == novel.chapters[5])
        for ref in novel.chapters { checkSegments(try await loader.chapter(ref, of: novel).paragraphs) }

        let stories = try await loader.list(site.shelves[1].url, from: site)
        let more = try await loader.list(try #require(stories.next), from: site)
        #expect(stories.novels.count == 25 && more.novels.count == 25 && !more.novels.contains(stories.novels[0]))
    }

    @Test func scpWiki() async throws {
        let site = SCPWiki()
        for one in site.shelves {
            let list = try await loader.list(one.url, from: site)
            #expect(list.novels.count > 50 && list.next != nil)
            let novel = try await loader.open(list.novels[one == site.shelves[0] ? 2 : 0])
            #expect(!novel.author.isEmpty && novel.credit?.contains(novel.author) == true)
            let chapter = try await loader.chapter(novel.chapters[0], of: novel)
            print(novel.title, "by", novel.author, "|", chapter.paragraphs.prefix(3), "|", chapter.paragraphs.suffix(2))
            #expect(chapter.paragraphs.count > 4)
            checkSegments(chapter.paragraphs)
        }
        let start = Date()
        #expect(try await loader.list(site.search("x"), from: site, for: "antimemetics qntm").novels.count > 3)
        let first = -start.timeIntervalSinceNow
        #expect(try await loader.list(site.search("x"), from: site, for: "science-fiction").novels.count == 50)
        print("first search \(first) s, second \(-start.timeIntervalSinceNow - first) s")
    }
}
