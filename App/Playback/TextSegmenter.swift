import Foundation

/// A piece of a chapter that is spoken, and highlighted, as one unit: a sentence, or a few short ones.
struct SpeechSegment: Hashable, Sendable {
    /// Index into `Chapter.paragraphs`, or `Chapter.titleIndex`.
    var paragraph: Int
    /// Where it is in that paragraph, in UTF-16 units.
    var range: NSRange
    /// Its text without the signs that a voice can't read.
    var speech: String
}

/// A chapter cut up for listening.
struct Track: Hashable, Sendable {
    var chapter: Chapter
    var segments: [SpeechSegment]

    init(_ chapter: Chapter) {
        self.chapter = chapter
        segments = TextSegmenter.segments(title: chapter.ref.title, paragraphs: chapter.paragraphs)
    }

    /// Which segment is at a place in the chapter. The start of the chapter is its title.
    /// - Parameter offset: where the sentence starts in that paragraph; 0 is its first sentence.
    func index(ofParagraph paragraph: Int, offset: Int = 0) -> Int {
        if offset > 0 {
            let exact = segments.lastIndex { $0.paragraph == paragraph && $0.range.location <= offset }
            if let exact { return exact }
        }
        return paragraph <= 0 ? 0 : segments.firstIndex { $0.paragraph >= paragraph } ?? 0
    }
}

/// Cuts chapters into the pieces that are read one by one.
enum TextSegmenter {
    /// Text is cut only where a sentence ends, but after this many characters without an end it is cut anyway.
    static let longest = 600
    /// Very short sentences are joined with their neighbours, for a natural flow, as long as the result isn't too long.
    private static let short = 45, longestJoined = 240

    /// Where a sentence ends. It goes on in “Well... yes”, in “Who is it?” she asked, and in Mr. J. Smith of No. 7.
    private static let sentenceEnd: String = {
        let abbreviations = SpokenText.short.keys.joined(separator: "|")
        let western =
            "(?<![.!?…]|\\b(?:\(abbreviations)|(?-i:[A-HJ-Z])))"  // not after "Mr" or an initial
            + "[.!?…]+[\"”’»)\\]]*"  // the marks, and the quotes and brackets that close after them
            + "(?!(?<=\\b(?:Nos?|pp?)\\.)\\s+\\d)"  // not in "No. 7" or "p. 45"
            + "(?-i:(?=\\s+[^\\p{Ll}\\s]|\\s*$))"  // only if no small letter follows
        let chinese = "[。！？]+[」』”’）]*"
        return western + "|" + chinese
    }()

    static func segments(title: String, paragraphs: [String]) -> [SpeechSegment] {
        var out: [SpeechSegment] = []
        for (index, text) in zip(Chapter.titleIndex..., [title] + paragraphs) {
            for range in ranges(in: text as NSString) {
                let speech = spoken((text as NSString).substring(with: range))
                if !speech.isEmpty { out.append(SpeechSegment(paragraph: index, range: range, speech: speech)) }
            }
        }
        return out
    }

    private static func ranges(in text: NSString) -> [NSRange] {
        let sentences = split(text, NSRange(location: 0, length: text.length), sentenceEnd)
        var out: [NSRange] = []
        for piece in sentences.flatMap({ cutIfTooLong(text, $0) }) {
            if let last = out.last, min(last.length, piece.length) < short,
                NSUnionRange(last, piece).length <= longestJoined
            {
                out[out.count - 1] = NSUnionRange(last, piece)
            } else {
                out.append(piece)
            }
        }
        return out
    }

    /// At commas if it can, otherwise between words.
    private static func cutIfTooLong(_ text: NSString, _ range: NSRange) -> [NSRange] {
        guard range.length > longest else { return [range] }
        for pattern in ["[,;:—–][\"”’]*(?=\\s|$)", "\\S(?=\\s)"] {
            let parts = split(text, range, pattern)
            guard parts.count > 1 else { continue }
            var out: [NSRange] = []
            for part in parts {
                if let last = out.last, NSUnionRange(last, part).length <= longest {
                    out[out.count - 1] = NSUnionRange(last, part)
                } else {
                    out.append(part)
                }
            }
            return out.flatMap {
                $0.length > longest && $0.length < range.length ? cutIfTooLong(text, $0) : cutAnywhere(text, $0)
            }
        }
        return cutAnywhere(text, range)
    }

    /// Last resort for one endless "word".
    private static func cutAnywhere(_ text: NSString, _ range: NSRange) -> [NSRange] {
        var out: [NSRange] = []
        var at = range.location
        while at < NSMaxRange(range) {
            var length = min(longest, NSMaxRange(range) - at)
            if at + length < text.length {
                length = max(1, text.rangeOfComposedCharacterSequence(at: at + length).location - at)
            }
            out.append(NSRange(location: at, length: length))
            at += length
        }
        return out
    }

    /// Cuts after every match, and leaves out the spaces at both ends of each piece.
    private static func split(_ text: NSString, _ range: NSRange, _ pattern: String) -> [NSRange] {
        let blank = CharacterSet.whitespacesAndNewlines
        func isBlank(_ i: Int) -> Bool { Unicode.Scalar(text.character(at: i)).map(blank.contains) ?? false }
        var out: [NSRange] = []
        var start = range.location
        let ends = NSRegularExpression.compiled(pattern).matches(in: text as String, range: range).map(\.range)
        for match in ends + [range] {
            var from = start
            var to = NSMaxRange(match)
            start = to
            while from < to, isBlank(from) { from += 1 }
            while to > from, isBlank(to - 1) { to -= 1 }
            if to > from { out.append(NSRange(location: from, length: to - from)) }
        }
        return out
    }

    /// Without quotes, brackets and other signs that a voice might read out.
    private static func spoken(_ text: String) -> String {
        var s = text.precomposedStringWithCanonicalMapping
        s = replace("(?<=\\w)’(?=\\w)", in: s, with: "'")
        s = replace("[\"“”‘’«»„\\[\\]【】「」『』()<>{}*#=_~^|\\\\]+", in: s, with: " ")
        s = replace("(?<=\\d)[—–](?=\\d)", in: s, with: "-")  // 1914–1918
        s = replace("[—–\\-]{2,}|[—–]", in: s, with: ", ")
        s = replace("\\.{2,}", in: s, with: "…")
        s = replace("\\s+([,.;:!?…])", in: s, with: "$1")
        s = replace("([,;:])(?:\\s*[,;:])+", in: s, with: "$1")
        s = replace("\\s+", in: s, with: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,;:"))
        return s.rangeOfCharacter(from: .alphanumerics) == nil ? "" : s
    }

    private static func replace(_ pattern: String, in text: String, with template: String) -> String {
        let all = NSRange(location: 0, length: text.utf16.count)
        return NSRegularExpression.compiled(pattern)
            .stringByReplacingMatches(in: text, range: all, withTemplate: template)
    }
}
