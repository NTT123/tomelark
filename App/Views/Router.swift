import SwiftUI

/// Opens the reader, which covers the whole screen, from any page.
@MainActor @Observable
final class Router {
    var reader: ReaderTarget?
}

/// A place in a novel to read or listen from.
struct ReaderTarget: Identifiable, Hashable {
    var novel: Novel
    var ref: ChapterRef
    var paragraph = 0
    /// Where the sentence starts in that paragraph.
    var offset = 0
    var id: URL { novel.id }
}

extension ReaderTarget {
    /// The saved place.
    init(novel: Novel, progress: ReadingProgress) {
        self.init(novel: novel, ref: progress.chapter, paragraph: progress.paragraph, offset: progress.offset)
    }

    /// The start of a chapter, or the saved place if that is in it.
    init(novel: Novel, ref: ChapterRef, saved: ReadingProgress?) {
        if let saved, saved.chapter.url == ref.url {
            self.init(novel: novel, progress: saved)
        } else {
            self.init(novel: novel, ref: ref)
        }
    }
}
