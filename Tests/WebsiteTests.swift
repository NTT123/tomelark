import Foundation
import Testing

@testable import Tomelark

@Suite struct HTMLTests {
    @Test func knowsTheNamesOfCharacters() {
        let text =
            "<p>Caf&eacute; &Agrave; la&nbsp;carte&hellip; &#8364;5 &#x20AC;6 &yuml;&nonsense; R&amp;D &amp;lt; so&shy;fa</p>"
        #expect(HTML.paragraphs(text) == ["Café À la carte… €5 €6 ÿ&nonsense; R&D &lt; sofa"])
        #expect(HTML.paragraphs("<main>One</main><article>Two</article><nav>Three") == ["One", "Two", "Three"])
    }
}

@Suite struct GutenbergTests {
    private let site = Gutenberg()
    private let novel = Novel(
        url: URL(string: "https://www.gutenberg.org/ebooks/12")!, title: "Salt and Sea", language: "", chapters: [])
    private let about = """
        <p>\nSummary:\nTwo &quot;friends&quot;.\n</p><p>Subject: Sea stories</p><p>Subject: Sailors -- Fiction</p>
        <p>Subject: Sea stories</p><p>Subject: Humor</p>
        <rights>Public domain in the USA.</rights><dcterms:language>fr</dcterms:language>
        """

    @Test func readsAList() {
        let feed = """
            <feed><title>Books</title><link rel="next" type="x" href="/ebooks/search.opds/?query=a&amp;start_index=26"/>
            <entry><id>https://www.gutenberg.org/ebooks/authors/search.opds/?query=a</id><title>Authors</title>
            <content type="text">2 authors</content></entry>
            <entry><id>https://www.gutenberg.org/ebooks/12.opds</id><title>Salt &amp; Sea</title><content type="text">Jane Doe</content></entry>
            <entry><id>https://www.gutenberg.org/ebooks/345.opds</id><title>No Author
            </title><content type="text">55 downloads</content></entry></feed>
            """
        let list = site.list(feed, for: "a")
        #expect(list.next?.absoluteString == "https://www.gutenberg.org/ebooks/search.opds/?query=a&start_index=26")
        #expect(
            list.novels.map(\.title) == ["Salt & Sea", "No Author"] && list.novels.map(\.author) == ["Jane Doe", ""])
        #expect(
            list.novels[1].url.absoluteString == "https://www.gutenberg.org/ebooks/345"
                && list.novels[1].website() is Gutenberg)
        #expect(site.search("a & b").absoluteString.hasSuffix("search.opds/?query=a%20%26%20b&sort_order=downloads"))
    }

    @Test func cutsABookIntoChapters() throws {
        let long = String(repeating: "The sea was calm that day, and nobody said a word. ", count: 30)
        let page = """
            <header id="pg-header"><h2>The eBook</h2><div id="pg-start-separator"><span>*** START ***</span>
            </div></header><h1>Salt<br>and Sea</h1><h2>by Jane Doe</h2><p>Printed in <i>Paris</i></p>
            <h2><span class="pagenum">{ix}</span><img src="p.jpg" alt="PREFACE."></h2><p>\(long)</p>
            <h2>CONTENTS</h2><p class="toc"><a href="#c1" class="x">Chapter I</a></p>
            <h2>List of Illustrations</h2><p>The boat 3</p><h2>S A L T and S E A</h2>
            <h2>PART ONE</h2><h3><a id="c1"></a>CHAPTER I.<br/>The <i>Boat</i></h3>
            <p><span class="drop"><img src="t.jpg" alt="T"></span>he <span class="pagenum">[Pg 3]</span><i>boat</i><a href="#f1">[1]</a>
            was&#160;old &amp; sm&#97;ll.</p><hr><p>&#8220;Really?&#8221;<br>she asked.</p><p>\(long)</p>
            <h3>CHAPTER XIV</h3><p>\(long)</p><h3><img src="x.png" alt="A drawing"></h3><p>More of it.</p>
            <h4>A letter</h4><p>Dear Ann</p><h2>The Gull</h2><h3>by John Doe</h3><p>\(long)</p><h2>FOOTNOTES:</h2><p>[1] A cog</p>
            <section class="pg-boilerplate" id="pg-footer"><p>License</p></section>
            """
        let book = try site.book(novel, from: [about, page])
        #expect(
            book.novel.language == "fr" && book.novel.summary == "Two \"friends\"."
                && book.novel.genres == ["Sea stories", "Humor"])
        #expect(
            book.novel.credit == Gutenberg.notice
                && book.novel.license?.absoluteString == "https://www.gutenberg.org/license")
        #expect(
            book.parts.map(\.title) == [
                "PREFACE.", "PART ONE · Chapter 1. The Boat", "Chapter 14", "The Gull · by John Doe",
            ])
        #expect(book.start == 1)
        #expect(book.parts[1].paragraphs.prefix(3) == ["The *boat* was old & small.", "“Really?”", "she asked."])
        #expect(book.parts[2].paragraphs.suffix(3) == ["More of it.", "A letter", "Dear Ann"])
        #expect(throws: FetchError.self) { try site.book(novel, from: [about, "<html>Sorry</html>"]) }
        let bought = about.replacingOccurrences(of: "Public domain in the USA.", with: "Copyrighted. Read the notice.")
        #expect(throws: FetchError.self) { try site.book(novel, from: [bought, page]) }
    }

    @Test func cutsBooksWithoutChapters() throws {
        let page =
            "<div id=\"pg-start-separator\"></div><h1>Salt and Sea</h1><h2>By Jane Doe</h2>"
            + String(repeating: "<p>\(String(repeating: "word ", count: 200))</p>", count: 150)
        let parts = try site.book(novel, from: [about, page + "<section id=\"pg-footer\">"]).parts
        #expect(parts.map(\.title) == ["Salt and Sea", "Salt and Sea (2)", "Salt and Sea (3)"])
        #expect(parts.reduce(0) { $0 + $1.paragraphs.count } == 150)
    }

    /// Only the title page goes, not what is short after it.
    @Test func keepsShortPoems() throws {
        let page = """
            <div id="pg-start-separator"></div><p>[Picture: Cover]</p><h1>Salt and Sea</h1><p>Paris, 1901</p><h2>Contents</h2>
            <table><tr><td>The Tide</td><td>1</td></tr></table><h2>The Tide</h2><p>Out it goes,</p><p>and in.</p>
            <h2>The Gull</h2><p>White.</p><section id="pg-footer">
            """
        let parts = try site.book(novel, from: [about, page]).parts
        #expect(parts.map(\.title) == ["The Tide", "The Gull"] && parts[0].paragraphs.count == 2)
        #expect(HTML.paragraphs("<table><tr><td>The Tide</td><td>1</td></tr></table>") == ["The Tide 1"])
    }

    @Test(arguments: [
        ("CHAPTER XIV. The End", "Chapter 14. The End"), ("Chapter I I am born", "Chapter 1 I am born"), ("IX", "9"),
        ("XLII. Home", "42. Home"),
        ("I am born", "I am born"), ("LETTER IV", "Letter 4"), ("Mix", "Mix"), ("Chapter 3", "Chapter 3"),
        ("Civil war", "Civil war"),
    ]) func readsRomanNumbers(title: String, expected: String) { #expect(Gutenberg.numbered(title) == expected) }
}

@Suite struct SCPWikiTests {
    private let site = SCPWiki()

    @Test func readsItsLists() {
        let stories = """
            <p><a href="/foundation-tales">All</a></p><p><a href="/the-door">The &quot;Door&quot;</a> (rating: 12, comments: 3)<br />
            <a href="/scp-1">SCP-1</a> (+99): posted <span>today</span> by Someone</p>
            <span class="target"><a href="/top-rated-tales/p/2">2</a></span><span class="target"><a href="/top-rated-tales/p/3">next &raquo;</a></span>
            """
        let list = site.list(stories, for: "")
        #expect(
            list.novels.map(\.title) == ["The \"Door\"", "SCP-1"] && list.novels.allSatisfy { $0.website() is SCPWiki })
        #expect(list.next?.absoluteString == "https://scp-wiki.wikidot.com/top-rated-tales/p/3")
    }

    @Test func searchesAllStories() {
        let index = """
            {"a": {"link": "a", "title": "Quiet Door - SCP Foundation", "creator": "Ann", "rating": 5, "tags": ["tale", "horror"], "hubs": []},
             "b": {"link": "b", "title": "A Door", "rating": 70, "tags": []}, "c": {"link": "c", "title": "SCP-7 and I", "rating": null}}
            """
        func titles(_ words: String) -> [String] { site.list(index, for: words).novels.map(\.title) }
        #expect(
            titles("door") == ["A Door", "Quiet Door"] && titles("ann horror") == ["Quiet Door"]
                && titles("cat").isEmpty)
        #expect(titles("scp 7") == ["SCP-007", "SCP-7 and I"] && titles("4999") == ["SCP-4999"])
        #expect(site.list(index, for: "ann").novels[0].url.absoluteString == "https://scp-wiki.wikidot.com/a")
    }

    @Test func opensAStoryWithItsCredit() throws {
        let novel = Novel(url: URL(string: site.address + "the-door")!, title: "The Door", language: "en", chapters: [])
        let story = """
            <div id="page-content"><div id="u-author_block"><p>▸ More by this Author ◂</p></div><p>{$comments2}</p>
            <div class="page-rate-widget-box"><span>rating: +12</span></div><p>It was <em>open</em>.<sup class="footnoteref">
            <a>1</a></sup></p><div class="scp-image-block"><img src="a.jpg" alt="b" /><div class="scp-image-caption"><p>A door</p></div></div>
            <div class="collapsible-block"><div class="collapsible-block-folded"><a class="collapsible-block-link" href="x">+&nbsp;Diary</a></div>
            <div class="collapsible-block-unfolded-link"><a class="collapsible-block-link" href="x">-&nbsp;Close</a></div><p>Day 1</p></div>
            <div class="footnotes-footer"><div class="title">Footnotes</div></div>
            """
        let credit = """
            <div class="licensebox"><p>Cite this page as:</p><blockquote><p>&quot;<a href="/the-door">The Door</a>&quot; by Ann Lee and Bo, from the
            <a href="https://scpwiki.com">SCP Wiki</a>. Source: <a href="https://scpwiki.com/the-door">https://scpwiki.com/the-door</a>. Licensed under
            <a href="https://creativecommons.org/licenses/by-sa/3.0/">CC BY-SA</a>.</p></blockquote></div>
            """
        let book = try site.book(novel, from: [story + credit])
        #expect(book.parts == [Book.Part(title: "The Door", paragraphs: ["It was *open*.", "Diary", "Day 1"])])
        #expect(book.novel.author == "Ann Lee and Bo" && book.novel.license != nil)
        #expect(
            book.novel.credit?.hasPrefix(
                "\"The Door\" by Ann Lee and Bo, from the SCP Wiki. Source: https://scpwiki.com/the-door. Licensed under CC BY-SA."
            ) == true
        )
        #expect(throws: FetchError.self) { try site.book(novel, from: [story + "<div class=\"licensebox\"></div>"]) }
    }
}
