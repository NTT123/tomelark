import Foundation

/// Turns text into tokens for the voice: numbers that stand for letters, for the sounds of known words, and for pauses.
///
/// It must give exactly the same numbers as `training/tts/text.py`, which prepared the texts that the voice was trained
/// on and explains how this works. A test compares them. It suits any language that is written with letters.
struct Tokenizer: Sendable {
    private let id: [Unicode.Scalar: Int]
    private let sounds: [Substring: Int]
    private let words: Pronunciations?

    private static let start = 1, gap = 2
    /// Of two marks in a row, the one with the higher number stays.
    private static let marks: [String: Int] = [",": 3, ".": 4, "?": 5]
    private static let firstLetter = 6
    /// The mark that each punctuation sign counts as.
    private static let markOf: [Unicode.Scalar: String] = {
        var out: [Unicode.Scalar: String] = [:]
        for (mark, signs) in [",": ",;:()[]–—…、，；：،؛", ".": ".!。！۔।", "?": "?？؟"] {
            for sign in signs.unicodeScalars { out[sign] = mark }
        }
        return out
    }()
    /// Letters that are read like others if the voice doesn't know them.
    private static let like: [Unicode.Scalar: String] = [
        "æ": "ae", "œ": "oe", "ø": "o", "ł": "l", "ß": "ss", "đ": "d", "ð": "th", "þ": "th", "ı": "i",
    ]

    /// - Parameters:
    ///   - letters: the ones that the voice knows, in its order.
    ///   - sounds: the same for the sounds in `words`.
    ///   - words: those that are read by their sounds instead of their letters.
    init(letters: [String], sounds: [String] = [], words: Pronunciations? = nil) {
        id = Dictionary(uniqueKeysWithValues: zip(letters.map { $0.unicodeScalars.first! }, Self.firstLetter...))
        self.sounds = Dictionary(
            uniqueKeysWithValues: zip(sounds.map { Substring($0) }, (Self.firstLetter + letters.count)...))
        self.words = words
    }

    /// - Parameter text: with numbers and short forms written out, see `SpokenText`.
    func encode(_ text: String) -> [Int] {
        var ids = [Self.start]
        for item in Self.split(text) {
            if let mark = Self.marks[item] {
                if ids.last == Self.gap { ids[ids.count - 1] = mark }
                continue
            }
            let spelled = spell(item)
            if !spelled.isEmpty { ids += spelled + [Self.gap] }
        }
        if ids.last == Self.gap { ids[ids.count - 1] = Self.marks["."]! }
        return ids
    }

    /// The sounds of a word if they are known, otherwise its letters. "Yacht's" are the sounds of "yacht", and "'s".
    private func spell(_ word: String) -> [Int] {
        // An unknown letter is read without its accent or like others, see `plain`, or not at all.
        let letters = word.unicodeScalars.flatMap { id[$0] == nil ? Self.plain($0) : [$0] }.filter { id[$0] != nil }
        let ids = letters.compactMap { id[$0] }
        guard let words else { return ids }
        if let known = words.sounds(of: letters[...]) { return known.compactMap { sounds[$0] } }
        if let end = letters.lastIndex(of: "'"), end > 1, let known = words.sounds(of: letters[..<end]) {
            return known.compactMap { sounds[$0] } + ids[end...]
        }
        return ids
    }

    /// What stands for a letter that the voice doesn't know: the same without its accent, or others.
    private static func plain(_ c: Unicode.Scalar) -> [Unicode.Scalar] {
        if let others = like[c] { return Array(others.unicodeScalars) }
        return String(c).decomposedStringWithCompatibilityMapping.unicodeScalars
            .filter { $0.properties.canonicalCombiningClass == .notReordered }
    }

    /// Letters, the accents that some scripts put on them, and digits.
    private static func inWord(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
            .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber:
            true
        default: false
        }
    }

    /// Its words in small letters, and the marks , . ? between them.
    private static func split(_ text: String) -> [String] {
        let visible = String(
            String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        let tidy = visible.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "\\.{2,}|\\s-+\\s", with: "…", options: .regularExpression)
        // With spaces around it, every sign has one before it and one after it, and the last word ends.
        let scalars = [" "] + Array(tidy.unicodeScalars) + [" ", " "]
        var items: [String] = []
        var word = ""
        for i in 1..<(scalars.count - 1) {
            let c = scalars[i]
            let inside = inWord(scalars[i - 1]) && inWord(scalars[i + 1])
            if inWord(c) || (inside && (c == "'" || c == "’")) {
                word += c == "’" ? "'" : c.properties.lowercaseMapping
                continue
            }
            if !word.isEmpty {
                items.append(word)
                word = ""
            }
            if let mark = markOf[c], let last = items.last, !(inside && c == ".") {
                if let old = marks[last] {
                    items[items.count - 1] = marks[mark]! > old ? mark : last
                } else {
                    items.append(mark)
                }
            }
        }
        return items.last == "," ? items.dropLast() : items
    }
}

/// How words are spoken: a file with a word and its sounds in every line, such as "yacht Y AA1 T". The lines are
/// sorted, so a word is found by halving the file again and again, without reading all of it.
struct Pronunciations: Sendable {
    private let lines: Data

    init?(_ file: URL) {
        guard let data = try? Data(contentsOf: file, options: .alwaysMapped) else { return nil }
        lines = data
    }

    func sounds(of word: ArraySlice<Unicode.Scalar>) -> [Substring]? {
        let wanted = Array(String(String.UnicodeScalarView(word)).utf8) + [UInt8(ascii: " ")]
        let newLine = UInt8(ascii: "\n")
        var low = 0
        var high = lines.count
        while low < high {
            // The line around the middle
            let start = lines[low..<(low + high) / 2].lastIndex(of: newLine).map { $0 + 1 } ?? low
            let end = lines[start..<high].firstIndex(of: newLine) ?? high
            let line = lines[start..<end]
            if line.starts(with: wanted) {
                return String(decoding: line.dropFirst(wanted.count), as: UTF8.self).split(separator: " ")
            }
            if line.lexicographicallyPrecedes(wanted) { low = end + 1 } else { high = start }
        }
        return nil
    }
}
