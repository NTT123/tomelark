import Foundation

@testable import Tomelark

/// The smallest example of a `Website`: one list, no search, and a page for every chapter.
struct SmallSite: Website {
    let name = "Small site"
    let address: String

    var shelves: [Shelf] { [Shelf(name: "All novels", url: URL(string: address + "all.html")!)] }
    /// The whole list, in which `list` then looks for the words.
    func search(_ words: String) -> URL { shelves[0].url }

    func list(_ html: String, for words: String) -> NovelList {
        let novels = links(in: html).map { Novel(url: $0.url, title: $0.text, language: "en", chapters: []) }
        return NovelList(novels: novels.filter { words.isEmpty || $0.title.localizedStandardContains(words) })
    }

    /// Only the table of contents. The pages of the chapters are loaded later, one by one.
    func pageURLs(of novel: Novel) -> [URL] { [novel.url] }

    func book(_ novel: Novel, from html: [String]) throws -> Book {
        Book(novel: novel, parts: links(in: html[0]).map { Book.Part(title: $0.text, page: $0.url) })
    }

    private func links(in html: String) -> [(url: URL, text: String)] {
        HTML.matches("<a href=\"(.*?)\">(.*?)</a>", in: html).map { (URL(string: address + $0[1])!, HTML.line($0[2])) }
    }
}
