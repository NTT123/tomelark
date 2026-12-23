import Foundation

/// A website with novels or stories that everybody may read and pass on. `NovelLoader` loads its pages, so a website
/// only says which ones, and what is on them. `Tests/SmallSite.swift` is the smallest example, `SCPWiki` a real one.
///
/// Such websites are there for people, not for robots: the app only loads what the reader has asked for, and only once.
protocol Website: Sendable {
    var name: String { get }
    /// What the addresses of all its novels start with.
    var address: String { get }

    /// Its lists, for the page Discover.
    var shelves: [Shelf] { get }
    /// Where to look for words from a title or an author. If the website has no search, this can be the address of a list:
    /// `list` gets the words too, and picks the novels that fit.
    func search(_ words: String) -> URL
    /// The novels on one page of a list, or on the one that `search` leads to. What the page doesn't say about them stays
    /// empty, also their language: `book` fills it in when the reader opens one.
    /// - Parameters:
    ///   - html: what was loaded.
    ///   - words: what the reader looks for; empty for a shelf.
    func list(_ html: String, for words: String) -> NovelList

    /// The pages that hold the whole text of a novel, or at least its table of contents. They are loaded together when the
    /// reader opens it.
    func pageURLs(of novel: Novel) -> [URL]
    /// Cuts these pages into chapters. Throws `FetchError.copyrighted` if the text isn't free.
    func book(_ novel: Novel, from html: [String]) throws -> Book
    /// The text on the page of a single chapter, for websites that have such pages, see `Book.Part.page`.
    func paragraphs(_ html: String) -> [String]
}

extension Website {
    func paragraphs(_ html: String) -> [String] { HTML.paragraphs(HTML.starred(html)) }
}

let websites: [any Website] = [Gutenberg(), SCPWiki()]

extension Novel {
    /// Where it comes from; nil if it is in a folder.
    func website(in list: [any Website] = websites) -> (any Website)? {
        list.first { url.absoluteString.hasPrefix($0.address) }
    }
}

/// One of a website's lists. Those that are read most, or liked best, come first.
struct Shelf: Hashable {
    var name: String
    var url: URL
}

struct NovelList {
    /// Still without their chapters.
    var novels: [Novel]
    /// Where the list goes on.
    var next: URL?
}

/// A whole novel. `NovelLoader` numbers its chapters.
struct Book {
    var novel: Novel
    var parts: [Part]
    /// The part where the story begins, after a preface and the like.
    var start = 0

    struct Part: Equatable {
        var title: String
        var paragraphs: [String] = []
        /// Where the text is if every chapter has a page of its own. It is loaded when the reader comes to the chapter.
        var page: URL?
        var length: Int { paragraphs.reduce(0) { $0 + $1.count } }

        /// Hours of text in one piece would be slow to show.
        func shortened() -> [Part] {
            let longest = length / (length / 60_000 + 1)
            var out = [Part(title: title)]
            var letters = 0  // in the last of them
            for paragraph in paragraphs {
                if letters > longest {
                    out.append(Part(title: "\(title) (\(out.count + 1))"))
                    letters = 0
                }
                out[out.count - 1].paragraphs.append(paragraph)
                letters += paragraph.count
            }
            return out
        }
    }
}
