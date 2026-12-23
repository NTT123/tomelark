import Foundation

// `Library` saves these on the phone. A property that is added later has to be optional: without that, the app couldn't
// read the libraries that older versions have saved. `readsTheLibraryOfVersion1` in the tests watches over it.

struct Novel: Codable, Hashable, Identifiable, Sendable {
    /// Its page or its folder on the web.
    var url: URL
    var title: String
    var author = ""
    /// A code such as "en-US". It decides which voice reads the novel.
    var language: String
    var genres: [String] = []
    var summary = ""
    var isComplete = false
    var cover: URL?
    /// Who has to be named, and on what terms the text may be used.
    var credit: String?
    var license: URL?
    /// Empty for a novel from a website's list, until `NovelLoader.open` has loaded it.
    var chapters: [ChapterRef]
    /// Where the story begins, if something stands before it, such as a preface.
    var start: ChapterRef?

    var id: URL { url }

    /// The next chapter for a step of 1, the previous one for -1.
    func chapter(_ step: Int, from ref: ChapterRef) -> ChapterRef? {
        step < 0 ? chapters.last { $0.number < ref.number } : chapters.first { $0.number > ref.number }
    }
}

/// Where a chapter is, without its text.
struct ChapterRef: Codable, Hashable, Identifiable, Sendable {
    var url: URL
    var title: String
    /// 1 for the first one.
    var number: Int

    var id: URL { url }
}

struct Chapter: Hashable, Sendable {
    /// Stands for the title wherever paragraphs are counted. The first paragraph is 0.
    static let titleIndex = -1

    var ref: ChapterRef
    /// *Words between stars* are in italics.
    var paragraphs: [String]
    var previous: ChapterRef?
    var next: ChapterRef?
}

extension Chapter {
    init(_ ref: ChapterRef, of novel: Novel, paragraphs: [String]) {
        self.init(
            ref: ref, paragraphs: paragraphs, previous: novel.chapter(-1, from: ref), next: novel.chapter(1, from: ref))
    }
}
