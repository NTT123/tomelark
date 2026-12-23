import CryptoKit
import Foundation

/// Folders and files of the app.
enum Disk {
    /// A folder of the app, made if it isn't there. iOS may empty the caches when the phone is full.
    static func folder(_ name: String, in place: FileManager.SearchPathDirectory = .cachesDirectory) -> URL {
        let root = FileManager.default.urls(for: place, in: .userDomainMask)[0]
        let url = root.appending(path: "Tomelark/\(name)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A file name for any text.
    static func key(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func age(_ file: URL) -> TimeInterval {
        let date = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        return date.map { -$0.timeIntervalSinceNow } ?? .infinity
    }

    /// Marks a file as used just now, for `trim`.
    static func touch(_ file: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
    }

    /// Where to write a file first, so that nobody ever finds half of it. `move` then puts it in its place.
    static func draft(of file: URL) -> URL {
        let draft = file.deletingPathExtension().appendingPathExtension("part." + file.pathExtension)
        try? FileManager.default.removeItem(at: draft)
        return draft
    }

    static func move(_ draft: URL, to file: URL) throws {
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: draft, to: file)
    }

    /// Deletes the least recently used files once a cache folder grows past `limit` bytes.
    static func trim(_ folder: URL, to limit: Int) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files =
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        var items = files.compactMap { url -> (url: URL, size: Int, date: Date)? in
            guard let v = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
        }
        var total = items.reduce(0) { $0 + $1.size }
        items.sort { $0.date < $1.date }
        for item in items where total > limit {
            try? FileManager.default.removeItem(at: item.url)
            total -= item.size
        }
    }
}
