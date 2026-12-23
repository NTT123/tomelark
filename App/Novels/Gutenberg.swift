import Foundation

/// Project Gutenberg, with nearly 80,000 books that are in the public domain in the USA.
///
/// Its lists come from the feed that it makes for reading apps. That is an old one which may end in 2027; what replaces
/// it only has to be read in `list` and `book`.
struct Gutenberg: Website {
    let name = "Project Gutenberg"
    let address = "https://www.gutenberg.org/"
    /// The license asks for these sentences, and a link to it, wherever a book is shown.
    static let notice =
        "This eBook is for the use of anyone anywhere in the United States and most other parts of the world at no cost "
        + "and with almost no restrictions whatsoever. You may copy it, give it away or re-use it under the terms of the "
        + "Project Gutenberg License included with this eBook or online at www.gutenberg.org. If you are not located in "
        + "the United States, you will have to check the laws of the country where you are located before using this eBook."

    var shelves: [Shelf] {
        [("Novels", 645), ("Sci-fi", 638), ("Mystery", 640), ("Adventure", 644)].map { name, number in
            Shelf(name: name, url: URL(string: address + "ebooks/bookshelf/\(number).opds?sort_order=downloads")!)
        }
    }

    func search(_ words: String) -> URL {
        var url = URLComponents(string: address + "ebooks/search.opds/")!
        url.queryItems = [.init(name: "query", value: words), .init(name: "sort_order", value: "downloads")]
        return url.url!
    }

    func list(_ html: String, for words: String) -> NovelList {
        let novels = HTML.matches("<entry>(.*?)</entry>", in: html).compactMap { entry -> Novel? in
            guard let number = HTML.first("<id>[^<]*/ebooks/(\\d+)\\.opds</id>", in: entry[1]),
                let title = HTML.first("<title>(.*?)</title>", in: entry[1])
            else { return nil }  // an author or a subject
            let author = HTML.line(HTML.first("<content[^>]*>(.*?)</content>", in: entry[1]) ?? "")
            return Novel(
                url: URL(string: address + "ebooks/" + number)!, title: HTML.line(title),
                author: HTML.first("^\\d+ downloads$", in: author) == nil ? author : "", language: "", isComplete: true,
                cover: URL(string: address + "cache/epub/\(number)/pg\(number).cover.medium.jpg"), chapters: [])
        }
        let next = HTML.first("<link rel=\"next\"[^>]*href=\"/([^\"]*)\"", in: html)
        return NovelList(novels: novels, next: next.flatMap { URL(string: address + HTML.line($0)) })
    }

    /// The feed's page about the book, and the book itself.
    func pageURLs(of novel: Novel) -> [URL] {
        [".opds", ".html.images"].map { URL(string: novel.url.absoluteString + $0)! }
    }

    func book(_ novel: Novel, from html: [String]) throws -> Book {
        let about = html[0]
        guard let language = HTML.first("<dcterms:language>(.*?)</dcterms:language>", in: about),
            let rights = HTML.first("<rights>(.*?)</rights>", in: about)
        else { throw FetchError.unreadable }
        guard rights.hasPrefix("Public domain") else { throw FetchError.copyrighted }
        var novel = novel
        novel.language = language
        novel.summary = HTML.line(HTML.first("<p>\\s*Summary:(.*?)</p>", in: about) ?? "")
        // The feed names them twice. Those with a -- say what the book is about.
        let subjects = HTML.matches("<p>Subject: (.*?)</p>", in: about).map { HTML.line($0[1]) }
        novel.genres = subjects.reduce(into: []) { genres, subject in
            if genres.count < 3, !subject.contains("--"), !genres.contains(subject) { genres.append(subject) }
        }
        novel.credit = Self.notice
        novel.license = URL(string: address + "license")
        let parts = try chapters(of: html[1], title: novel.title)
        // Chapter 1, Letter 1, or just 1
        let start = parts.firstIndex { HTML.first("(?:^|· )(?:(?:\(Self.divisions)) )?1\\b", in: $0.title) != nil }
        return Book(novel: novel, parts: parts, start: start ?? 0)
    }

    /// Cuts the page of a whole book into chapters: a new one starts at every heading.
    /// `cutsABookIntoChapters` in the tests shows what such a page looks like.
    private func chapters(of page: String, title book: String) throws -> [Book.Part] {
        guard let start = page.range(of: "id=\"pg-start-separator\""),
            let header = page.range(of: "</div>", range: start.upperBound..<page.endIndex),
            let end = page.range(
                of: "<[^<>]*id=\"pg-footer\"", options: .regularExpression, range: header.upperBound..<page.endIndex)
        else { throw FetchError.unreadable }
        var body = HTML.starred(String(page[header.upperBound..<end.lowerBound]))
        // Page numbers, captions, and the letters that are pictures at the start of a chapter
        let extra = "pagenum|pageno|pgnum|caption"
        body = HTML.replace(
            "<(span|div|p)\\b[^>]*class=\"[^\"]*(?:\(extra))[^\"]*\"[^>]*>.*?</\\1>", in: body, with: "")
        body = HTML.replace("<img\\b[^>]*alt=\"(\\w)\"[^>]*>", in: body, with: "$1")

        var parts: [Book.Part] = []
        var above: [String] = []  // headings without any text below them, such as "Part One"
        var front = 0  // how many parts are only the title page
        for piece in HTML.replace("<h[1-3]\\b", in: body, with: "\u{0}$0").components(separatedBy: "\u{0}") {
            // Without the pool, the memory for all pieces would only be free again at the end. Some books have thousands.
            var (level, title, paragraphs) = autoreleasepool { Self.read(piece) }
            let isAuthor = parts.isEmpty && HTML.first("^(?:\\w+ )?by (?!the\\b)", in: title) != nil
            if isAuthor { title = "" }
            let isList = HTML.first("^(?:table of )?contents|^(?:list of )?illustrations", in: title) != nil

            if isList && paragraphs.allSatisfy({ $0.count < 200 }) || HTML.first("^footnotes", in: title) != nil {
                above = []
            } else if title.isEmpty, above.isEmpty, !parts.isEmpty {
                parts[parts.count - 1].paragraphs += paragraphs
            } else if !paragraphs.isEmpty {
                let names = (above + [title]).filter { !$0.isEmpty }
                let name = names.isEmpty ? book : names.joined(separator: " · ")
                parts.append(Book.Part(title: name, paragraphs: paragraphs))
                above = []
            } else if level == "1" || isAuthor || Self.letters(title) == Self.letters(book) {
                above = []
            } else if !title.isEmpty {
                above.append(title)
            }
            // Short texts belong to the title page, up to the last large heading, the author or the table of contents.
            // After that they can be poems.
            if ["", "1"].contains(level) || isAuthor || isList, parts.allSatisfy({ $0.length < 1000 }) {
                front = parts.count
            }
        }
        if front < parts.count { parts.removeFirst(front) }
        return parts.flatMap { $0.shortened() }
    }

    /// A heading and the text below it. The first piece of a page has no heading.
    private static func read(_ piece: String) -> (level: String, title: String, paragraphs: [String]) {
        let found = HTML.matches("^<h([1-3])\\b[^>]*>(.*?)</h[1-3]>(.*)", in: piece).first ?? ["", "", "", piece]
        // Links within the page are the numbers of footnotes, or a table of contents.
        let text = HTML.replace("<a\\b[^>]*href=\"#[^>]*>.*?</a>", in: found[3], with: "")
        return (found[1], title(found[2]), HTML.paragraphs(text))
    }

    private static func letters(_ text: String) -> String { text.lowercased().filter(\.isLetter) }

    /// What a heading says: "CHAPTER I.<br>The <i>Boat</i>" -> "Chapter 1. The Boat"
    private static func title(_ heading: String) -> String {
        // Some headings are pictures. If they are more than decoration, their description says it.
        let known = "preface|introduction|foreword|prologue|contents|list of illustrations|chapter"
        var s = HTML.replace("<img\\b[^>]*alt=\"((?:\(known))\\b[^\"]*)\"[^>]*>", in: heading, with: "$1")
        s = HTML.replace("\\b([IVXLC\\d]+)\\s*<br[^>]*>", in: s, with: "$1: ")
        return numbered(HTML.line(s.replacingOccurrences(of: "*", with: "")))
    }

    private static let divisions = "chapter|letter|book|part|volume|stave|act|scene"

    /// "CHAPTER XIV. The End" -> "Chapter 14. The End", and "IX" -> "9"
    static func numbered(_ title: String) -> String {
        let pattern = "^(?:(\(divisions))\\s+([ivxlc]+)\\b|([ivxlc]+)(?=[.:]|$))"
        guard let found = HTML.matches(pattern, in: title).first else { return title }
        let word = found[1].capitalized
        return (word.isEmpty ? "" : word + " ") + "\(value(ofRoman: found[2] + found[3]))"
            + title.dropFirst(found[0].count)
    }

    /// Every letter counts, but one before a larger one is subtracted: XIV is 10 - 1 + 5.
    private static func value(ofRoman numeral: String) -> Int {
        let values = numeral.lowercased().map { ["i": 1, "v": 5, "x": 10, "l": 50, "c": 100][$0]! }
        var sum = 0
        for (value, next) in zip(values, values.dropFirst() + [0]) { sum += value < next ? -value : value }
        return sum
    }
}
