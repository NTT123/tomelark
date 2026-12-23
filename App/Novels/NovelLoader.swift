import Foundation

/// Loads novels and their chapters: from a folder on the web, such as `novels/` in this project, or from a `Website`.
/// It keeps a copy of everything on the phone, so what was loaded once can be read again without a connection.
actor NovelLoader {
    static let shared = NovelLoader()
    static let defaultAddress = "https://github.com/NTT123/tomelark/tree/main/novels"
    /// Where Settings keeps another address.
    static let addressKey = "novels"

    private let givenAddress: URL?
    private let websites: [any Website]
    private let copies: URL
    /// When the reader last asked for changes. Copies from before that are looked up again.
    private var refreshed = Date.distantPast
    /// What is being loaded. The page and the player often want the same chapter at the same time.
    private var downloads: [URL: Task<String, any Error>] = [:]

    /// - Parameter address: the folder with the novels; without one it is the address in Settings. A folder on the Mac
    ///   will do too, as in the tests.
    init(
        address: URL? = nil, websites: [any Website] = Tomelark.websites, copies: URL = Disk.folder("Novels")
    ) {
        givenAddress = address
        self.websites = websites
        self.copies = copies
    }

    /// The folder with the novels.
    private var folder: URL {
        get throws {
            if let givenAddress { return givenAddress }
            let typed = UserDefaults.standard.string(forKey: Self.addressKey) ?? ""
            let isEmpty = typed.allSatisfy(\.isWhitespace)
            guard let folder = Self.folder(isEmpty ? Self.defaultAddress : typed) else {
                throw FetchError.badAddress(typed)
            }
            return folder
        }
    }

    /// The folder that somebody means by an address, or on the Mac by a path such as ~/novels. For the page of a folder
    /// on GitHub, that is where its files are.
    static func folder(_ typed: String) -> URL? {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPath = typed.hasPrefix("/") || typed.hasPrefix("~")
        let address = (typed.contains("://") ? "" : "https://") + typed
        guard var url = isPath ? URL(filePath: (typed as NSString).expandingTildeInPath) : URL(string: address) else {
            return nil
        }
        let host = url.host()?.lowercased() ?? ""
        guard host.contains(".") || host == "localhost" || url.isFileURL else { return nil }
        if url.lastPathComponent == "index.json" { url.deleteLastPathComponent() }
        // On GitHub: owner, repository, "tree", branch, folders
        let path = url.pathComponents.filter { $0 != "/" }
        guard ["github.com", "www.github.com"].contains(host), path.count > 1 else {
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            if parts?.path.hasSuffix("/") == false { parts?.path += "/" }
            return parts?.url
        }
        let repository = path[1].hasSuffix(".git") ? String(path[1].dropLast(4)) : path[1]
        let files = [path[0], repository, path.count > 3 ? path[3] : "HEAD"] + path.dropFirst(4)
        return URL(string: "https://raw.githubusercontent.com")!
            .appending(path: files.joined(separator: "/"), directoryHint: .isDirectory)
    }

    // MARK: Novels in a folder

    /// One novel in index.json.
    private struct Entry: Decodable {
        var folder: String, title: String, language: String, chapters: [String]
        var author: String?, summary: String?, genres: [String]?, complete: Bool?, cover: String?
    }

    /// The novels in the folder.
    /// - Parameter refresh: look for changes now, also in the chapters when they are opened. Otherwise once an hour.
    func novels(refresh: Bool = false) async throws -> [Novel] {
        if refresh { refreshed = Date() }
        let folder = try folder
        let entries: [Entry]
        do {
            let list = try await text(folder.appending(path: "index.json"))
            guard !list.contains("\u{FFFD}") else { throw FetchError.notUTF8("index.json") }
            entries = try JSONDecoder().decode([Entry].self, from: Data(list.utf8))
        } catch FetchError.notFound {
            throw FetchError.noList(folder)
        } catch let mistake as DecodingError {
            throw FetchError.badList(mistake)
        }
        return try entries.map { entry in
            guard Locale.Language(identifier: entry.language).languageCode?.isISOLanguage == true else {
                throw FetchError.badLanguage(entry.language)
            }
            let folder = folder.appending(path: entry.folder, directoryHint: .isDirectory)
            let chapters = entry.chapters.enumerated().map { i, title in
                let file = String(format: "%02d.md", i + 1)
                return ChapterRef(url: folder.appending(path: file), title: title, number: i + 1)
            }
            return Novel(
                url: folder, title: entry.title, author: entry.author ?? "", language: entry.language,
                genres: entry.genres ?? [], summary: entry.summary ?? "", isComplete: entry.complete ?? false,
                cover: entry.cover.map { folder.appending(path: $0) }, chapters: chapters)
        }
    }

    // MARK: Novels on websites

    /// One page of a website's list.
    /// - Parameter words: what `url` was made for, if it is the address of a search.
    func list(_ url: URL, from site: any Website, for words: String = "") async throws -> NovelList {
        let list = site.list(try await text(url, maxAge: words.isEmpty ? nil : 24 * 3600), for: words)
        assert(list.novels.allSatisfy { $0.website(in: [site]) != nil }, "Not all are at \(site.address)")
        return list
    }

    /// Finds the chapters of a novel that came from such a list. It looks again for a novel that was opened before, since
    /// a newer version of the app may cut it in another way.
    func open(_ novel: Novel) async throws -> Novel {
        guard let site = novel.website(in: websites) else {
            guard !novel.chapters.isEmpty else { throw FetchError.noChapters }
            return novel
        }
        do {
            return try await book(novel, from: site).novel
        } catch {
            guard !novel.chapters.isEmpty else { throw error }
            return novel
        }
    }

    private static let month: TimeInterval = 30 * 24 * 3600
    /// The one that was read last.
    private var lastBook: Book?

    private func book(_ novel: Novel, from site: any Website) async throws -> Book {
        if let lastBook, lastBook.novel.url == novel.url { return lastBook }
        let addresses = site.pageURLs(of: novel)
        var pages: [String] = []
        for url in addresses { pages.append(try await text(url, maxAge: Self.month)) }
        if let lastBook, lastBook.novel.url == novel.url { return lastBook }  // somebody else asked for it meanwhile
        var book: Book
        do {
            book = try site.book(novel, from: pages)
            if book.parts.isEmpty { throw FetchError.unreadable }
        } catch FetchError.unreadable {
            addresses.forEach(forget)
            throw FetchError.unreadable
        }
        var titles: [String: Int] = [:]
        book.novel.chapters = book.parts.enumerated().map { i, part in
            // The address of a chapter has its title, and a number if there are several of that name. So a saved place
            // stays right when a newer version of the app finds one chapter more at the start.
            titles[part.title, default: 0] += 1
            let count = titles[part.title]!
            var address = URLComponents(url: novel.url, resolvingAgainstBaseURL: false)!
            address.fragment = part.title + (count > 1 ? " \(count)" : "")
            return ChapterRef(url: address.url!, title: part.title, number: i + 1)
        }
        if book.start > 0 { book.novel.start = book.novel.chapters[book.start] }
        lastBook = book
        return book
    }

    // MARK: Chapters

    func chapter(_ ref: ChapterRef, of novel: Novel) async throws -> Chapter {
        guard let site = novel.website(in: websites) else {
            let text = try await text(ref.url)
            guard !text.contains("\u{FFFD}") else { throw FetchError.notUTF8(ref.url.lastPathComponent) }
            return Chapter(ref, of: novel, paragraphs: Markdown.paragraphs(text, title: ref.title))
        }
        let book = try await book(novel, from: site)
        let chapters = book.novel.chapters
        guard
            let index = chapters.firstIndex(where: { $0.url == ref.url })
                ?? chapters.indices.last(where: { $0 < ref.number })
        else { throw FetchError.unreadable }
        var paragraphs = book.parts[index].paragraphs
        if let page = book.parts[index].page {
            paragraphs = site.paragraphs(try await text(page, maxAge: Self.month))
            if paragraphs.isEmpty { forget(page) }
        }
        guard !paragraphs.isEmpty else { throw FetchError.unreadable }
        return Chapter(chapters[index], of: book.novel, paragraphs: paragraphs)
    }

    /// Loads the chapters after this one, for a journey without a connection. It leaves websites alone: from there, the
    /// app only loads what somebody wants to read now.
    func loadAhead(from ref: ChapterRef, of novel: Novel) async {
        guard novel.website(in: websites) == nil else { return }
        for later in novel.chapters.filter({ $0.number > ref.number }).prefix(10) { _ = try? await text(later.url) }
    }

    // MARK: Files

    /// The text at an address. The copy on the phone is used if it is young enough, or if there is no connection.
    /// - Parameter maxAge: in seconds; without it an hour, but never older than the last refresh.
    private func text(_ url: URL, maxAge: TimeInterval? = nil) async throws -> String {
        let copy = copy(of: url)
        let saved = try? String(contentsOf: copy, encoding: .utf8)
        let maxAge = maxAge ?? min(3600, Date().timeIntervalSince(refreshed))
        if let saved, Disk.age(copy) < maxAge { return saved }
        do {
            let download = downloads[url] ?? Task { try await Self.download(url) }
            downloads[url] = download
            defer { downloads[url] = nil }
            let new = try await download.value
            try? new.write(to: copy, atomically: true, encoding: .utf8)
            try Task.checkCancellation()  // whoever asked for it may have turned to something else
            return new
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard let saved else { throw error }
            return saved
        }
    }

    private func copy(of url: URL) -> URL { copies.appending(path: Disk.key(url.absoluteString)) }

    /// For a page that can't be read. The website may just have had a problem, and next time it is asked again.
    private func forget(_ url: URL) { try? FileManager.default.removeItem(at: copy(of: url)) }

    /// Project Gutenberg asks that apps say where their makers can be reached, on a web page or by e-mail. Fill this in
    /// before you give the app to others.
    private static let contact = ""

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.urlCache = nil  // `copies` does this
        if !contact.isEmpty { config.httpAdditionalHeaders = ["User-Agent": "Tomelark (\(contact))"] }
        return URLSession(configuration: config)
    }()

    private static func download(_ url: URL) async throws -> String {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: url)
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw FetchError(error, url)
        }
        switch (response as? HTTPURLResponse)?.statusCode ?? 200 {
        case 200:
            // Some servers send a web page instead of saying that there is no such file.
            if response.mimeType == "text/html", ["json", "md"].contains(url.pathExtension) {
                throw FetchError.notFound(url)
            }
            return String(decoding: data, as: UTF8.self)
        case 404: throw FetchError.notFound(url)
        case let code: throw FetchError.badResponse(code)
        }
    }
}
