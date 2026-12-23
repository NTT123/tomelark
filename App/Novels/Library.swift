import Foundation
import Observation

struct ReadingProgress: Codable, Hashable {
    var chapter: ChapterRef
    var paragraph: Int
    /// Where the sentence starts in that paragraph, in UTF-16 units like `SpeechSegment.range`.
    var offset: Int
}

struct LibraryEntry: Codable, Identifiable, Hashable {
    var novel: Novel
    var bookmarkedAt: Date?
    var openedAt: Date?
    var progress: ReadingProgress?
    var id: URL { novel.id }

    /// The saved offset, if the saved place is in this paragraph.
    func offset(in chapter: ChapterRef, paragraph: Int) -> Int? {
        progress?.chapter.url == chapter.url && progress?.paragraph == paragraph ? progress?.offset : nil
    }
}

/// Bookmarks, history and reading position, saved in one file on the phone.
@MainActor @Observable
final class Library {
    private(set) var entries: [URL: LibraryEntry] = [:]
    private let file: URL
    /// Whether the saved file has been read. `save()` must not write over it before.
    private var isLoaded = false
    private var saving: Task<Void, Never>?
    /// When `saving` will write the file.
    private var due = Date.distantFuture
    /// When it was last written.
    private var savedAt = Date.distantPast

    init(file: URL? = nil) {
        self.file = file ?? Disk.folder("Library", in: .applicationSupportDirectory).appending(path: "library.json")
        load()
    }

    /// Reads the saved file, if that hasn't worked yet. iOS sometimes starts an app before the phone was unlocked for the
    /// first time after it was switched on, and nobody can read the file until then.
    func load() {
        guard !isLoaded else { return }
        guard FileManager.default.fileExists(atPath: file.path) else {
            isLoaded = true
            return
        }
        guard let data = try? Data(contentsOf: file) else { return EventLog.shared.add("the library is locked") }
        let saved = try? JSONDecoder().decode([Readable<LibraryEntry>].self, from: data)
        if saved?.allSatisfy({ $0.value != nil }) != true {
            // The next `save()` writes over the file, so keep what couldn't be read.
            let copy = "library-unreadable-\(Int(Date().timeIntervalSince1970)).json"
            try? FileManager.default.copyItem(at: file, to: file.deletingLastPathComponent().appending(path: copy))
            EventLog.shared.add("a part of the library can't be read, see \(copy)")
        }
        for entry in saved?.compactMap(\.value) ?? [] where entries[entry.id] == nil { entries[entry.id] = entry }
        isLoaded = true
    }

    /// An entry that can't be read doesn't take the others with it.
    private struct Readable<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) { value = try? Value(from: decoder) }
    }

    var bookmarks: [LibraryEntry] {
        entries.values.filter { $0.bookmarkedAt != nil }
            .sorted { ($0.openedAt ?? $0.bookmarkedAt!) > ($1.openedAt ?? $1.bookmarkedAt!) }
    }
    var history: [LibraryEntry] {
        entries.values.filter { $0.openedAt != nil }.sorted { $0.openedAt! > $1.openedAt! }
    }

    func progress(_ novel: Novel) -> ReadingProgress? { entries[novel.id]?.progress }
    func offset(_ novel: Novel, _ chapter: ChapterRef, paragraph: Int) -> Int {
        entries[novel.id]?.offset(in: chapter, paragraph: paragraph) ?? 0
    }
    func isBookmarked(_ novel: Novel) -> Bool { entries[novel.id]?.bookmarkedAt != nil }

    func toggleBookmark(_ novel: Novel) {
        change(novel) { $0.bookmarkedAt = $0.bookmarkedAt == nil ? Date() : nil }
    }

    /// Remembers the place where somebody is. It moves with every sentence, and the file can have some megabytes, so for this
    /// it is only written twice a minute. The app also calls `save` after a pause, and when it is put away.
    /// - Parameter offset: where the sentence starts; nil keeps the saved one if the paragraph hasn't changed.
    func record(_ novel: Novel, _ chapter: ChapterRef, paragraph: Int, offset: Int? = nil) {
        change(novel, savesEvery: 30) {
            $0.openedAt = Date()
            $0.progress = ReadingProgress(
                chapter: chapter, paragraph: paragraph,
                offset: offset ?? $0.offset(in: chapter, paragraph: paragraph) ?? 0)
        }
    }

    /// Takes over new chapters and other news about the novels that are in the library.
    func refresh(_ novels: [Novel]) {
        for novel in novels {
            guard let entry = entries[novel.id], entry.novel != novel else { continue }
            change(novel) { $0.novel = novel }
        }
    }

    func removeFromHistory(_ entry: LibraryEntry) {
        change(entry.novel) {
            $0.openedAt = nil
            $0.progress = nil
        }
    }

    /// Changes the entry of a novel, or adds one, and saves the library a second later.
    /// - Parameter interval: how many seconds there have to be between one time and the next.
    private func change(_ novel: Novel, savesEvery interval: Double = 0, _ edit: (inout LibraryEntry) -> Void) {
        // An entry keeps its own version of the novel: the player may still have one without the newest chapters.
        var entry = entries[novel.id] ?? LibraryEntry(novel: novel)
        edit(&entry)
        entries[novel.id] = entry.bookmarkedAt == nil && entry.openedAt == nil ? nil : entry
        let time = max(Date(timeIntervalSinceNow: 1), savedAt.addingTimeInterval(interval))
        guard time < due else { return }
        due = time
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(time.timeIntervalSinceNow))
            if !Task.isCancelled { self?.save() }
        }
    }

    func save() {
        saving?.cancel()
        (due, savedAt) = (.distantFuture, Date())
        load()
        guard isLoaded else { return }
        try? JSONEncoder().encode(Array(entries.values)).write(to: file, options: .atomic)
    }
}
