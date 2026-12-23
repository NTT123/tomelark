import Foundation

/// The SCP Foundation, a large community that writes science fiction and horror together, as stories and as the files of
/// a secret organisation. Everything there is licensed under CC BY-SA 3.0: it may be passed on with the names of its
/// authors, a link to the original and the same license. Pictures can have other licenses, so the app doesn't load them.
struct SCPWiki: Website {
    let name = "SCP Foundation"
    let address = "https://scp-wiki.wikidot.com/"

    var shelves: [Shelf] {
        [("SCP stories", "top-rated-tales"), ("SCP files", "highest-rated-scps")].map { name, page in
            Shelf(name: name, url: URL(string: address + page)!)
        }
    }

    /// All stories, whatever the words are; `list` picks those that fit. The wiki's own search only works in a browser, so
    /// this is from the SCP Data API, which reads the wiki once a day and has no other connection with it.
    func search(_ words: String) -> URL { URL(string: "https://scp-data.tedivm.com/data/scp/tales/index.json")! }

    private struct Entry: Decodable {
        var link: String, title: String, creator: String?, rating: Int?, tags: [String]?
    }

    private func found(_ words: String, in index: String) -> [Novel] {
        let words = words.split(separator: " ")
        let entries =
            (try? JSONDecoder().decode([String: Entry].self, from: Data(index.utf8)).values).map(Array.init) ?? []
        let stories = entries.filter { entry in
            let text = "\(entry.title) \(entry.creator ?? "") \((entry.tags ?? []).joined(separator: " "))"
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
        return stories.sorted { ($0.rating ?? 0, $0.link) > ($1.rating ?? 0, $1.link) }.prefix(50).compactMap { entry in
            URL(string: address + entry.link).map {
                Novel(
                    url: $0, title: entry.title.replacingOccurrences(of: " - SCP Foundation", with: ""),
                    author: entry.creator ?? "",
                    language: "en", isComplete: true, chapters: [])
            }
        }
    }

    func list(_ html: String, for words: String) -> NovelList {
        if !words.isEmpty {
            // The files of the SCP Foundation have numbers.
            let file = HTML.first("^(?:scp)?[ -]*(\\d{1,4})$", in: words).flatMap { Int($0) }.map {
                String(format: "%03d", $0)
            }.map {
                Novel(
                    url: URL(string: address + "scp-" + $0)!, title: "SCP-" + $0, language: "en", isComplete: true,
                    chapters: [])
            }
            return NovelList(novels: (file.map { [$0] } ?? []) + found(words, in: html))
        }
        let entry = "<a href=\"/([^\"/]+)\">([^<]*)</a> \\((?:rating: |\\+)\\d"
        let novels = HTML.matches(entry, in: html).compactMap { found -> Novel? in
            guard let url = URL(string: address + found[1]) else { return nil }
            return Novel(url: url, title: HTML.line(found[2]), language: "en", isComplete: true, chapters: [])
        }
        let next = HTML.first("<a href=\"/([^\"]+)\">next", in: html)
        return NovelList(novels: novels, next: next.flatMap { URL(string: address + $0) })
    }

    func pageURLs(of novel: Novel) -> [URL] { [novel.url] }

    func book(_ novel: Novel, from html: [String]) throws -> Book {
        let page = html[0]
        guard let start = page.range(of: "id=\"page-content\">"),
            let end = page.range(of: "<div class=\"licensebox\">", range: start.upperBound..<page.endIndex)
        else { throw FetchError.unreadable }
        // Every page ends with a line such as: "Title" by Author, from the SCP Wiki. Source: address. Licensed under CC BY-SA.
        let line = "<p>(&quot;<a [^>]*>.{1,600}?Licensed under\\s*<a [^>]*>CC.BY-SA</a>.*?)</p>"
        guard let credit = HTML.first(line, in: String(page[end.upperBound...])),
            let author = HTML.first("</a>&quot; by (.*?), from the", in: credit)
        else { throw FetchError.copyrighted }
        var novel = novel
        novel.author = HTML.line(author)
        novel.credit = HTML.line(credit) + " Shown without its pictures and its layout."
        novel.license = URL(string: "https://creativecommons.org/licenses/by-sa/3.0/")

        var body = String(page[start.upperBound..<end.lowerBound])
        for later in ["<div class=\"footnotes-footer\"", "<div class=\"footer-wikiwalk-nav\""] {
            if let from = body.range(of: later) { body = String(body[..<from.lowerBound]) }
        }
        // The box with the votes, the numbers of footnotes, captions, "close" below what can be unfolded, and what is left of
        // the page's layout
        for extra in [
            "<ul class=\"creditRate\">.*?</ul>", "<div class=\"page-rate-widget-box\">.*?</div>",
            "<sup class=\"footnoteref\">.*?</sup>", "<div class=\"scp-image-caption[^>]*>.*?</div>",
            "<div class=\"collapsible-block-unfolded-link\">.*?</div>",
            "<div (?:id|class)=\"u-(?:author_block|faq)\">.*?</div>", "\\{\\$\\w+\\}",
        ] {
            body = HTML.replace(extra, in: body, with: "")
        }
        body = HTML.replace("(<a class=\"collapsible-block-link\"[^>]*>)\\+(?:&nbsp;|\\s)*", in: body, with: "$1")
        let paragraphs = HTML.paragraphs(HTML.starred(body))
        guard !paragraphs.isEmpty else { throw FetchError.unreadable }
        return Book(novel: novel, parts: Book.Part(title: novel.title, paragraphs: paragraphs).shortened())
    }
}
