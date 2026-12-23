import Foundation

/// Just enough to read web pages and feeds, with regular expressions.
enum HTML {
    private static func regex(_ pattern: String) -> NSRegularExpression {
        .compiled(pattern, [.caseInsensitive, .dotMatchesLineSeparators])
    }

    /// All matches: the whole one, and then each group.
    static func matches(_ pattern: String, in text: String) -> [[String]] {
        let ns = text as NSString
        return regex(pattern).matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map {
                m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0))
            }
        }
    }

    /// The first group of the first match, or all of it.
    static func first(_ pattern: String, in text: String) -> String? {
        let ns = text as NSString
        guard let m = regex(pattern).firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return ns.substring(with: m.range(at: m.numberOfRanges > 1 ? 1 : 0))
    }

    static func replace(_ pattern: String, in text: String, with template: String) -> String {
        let all = NSRange(location: 0, length: (text as NSString).length)
        return regex(pattern).stringByReplacingMatches(in: text, range: all, withTemplate: template)
    }

    /// The text in one line.
    static func line(_ html: String) -> String { paragraphs(html).joined(separator: " ") }

    /// Puts stars around what is in italics, see `Chapter.paragraphs`.
    static func starred(_ html: String) -> String {
        replace("<(i|em)\\b[^>]*>([^<\\s][^<]*)</\\1>", in: replace("\\*", in: html, with: ""), with: "*$2*")
    }

    /// The text without tags, one entry for each paragraph, heading, line of a list and so on.
    static func paragraphs(_ html: String) -> [String] {
        let blocks =
            "p|div|h[1-6]|li|ul|ol|dt|dd|tr|table|caption|blockquote|section|article|main|aside|header|footer|nav|figure"
            + "|figcaption|hr|pre"
        var s = replace("<!--.*?-->|<(script|style)\\b.*?</\\1>", in: html, with: "")
        s = replace("\\s+", in: s, with: " ")
        s = replace("<br\\b[^>]*>|</?(?:\(blocks))\\b[^>]*>", in: s, with: "\n")
        s = replace("</t[dh]>", in: s, with: " ")  // the cells of a table
        s = decode(replace("<[^>]+>", in: s, with: ""))
        s = replace("[^\\S\n]+", in: s, with: " ")
        return s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// &quot; and the like
    private static func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = text
        for name in Set(matches("&(#?\\w+);", in: text).map { $0[1] }) where name != "amp" {
            if let value = character(name) { out = out.replacingOccurrences(of: "&\(name);", with: value) }
        }
        return out.replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func character(_ name: String) -> String? {
        guard name.hasPrefix("#") else { return names[name] }
        let code = name.dropFirst().lowercased()
        let number = code.hasPrefix("x") ? UInt32(code.dropFirst(), radix: 16) : UInt32(code)
        return number.flatMap(Unicode.Scalar.init).map { String($0) }
    }

    private static let names: [String: String] = {
        var names = [
            "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "ndash": "–", "mdash": "—", "hellip": "…", "euro": "€",
            "lsquo": "‘", "rsquo": "’", "sbquo": "‚", "ldquo": "“", "rdquo": "”", "bdquo": "„",
            "lsaquo": "‹", "rsaquo": "›", "OElig": "Œ", "oelig": "œ", "Scaron": "Š", "scaron": "š",
            "ensp": " ", "emsp": " ", "thinsp": " ",
        ]
        // Those from U+00A0 to U+00FF, in order
        let latin = """
            nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute \
            micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml Aring AElig \
            Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash \
            Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute \
            ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc \
            uuml yacute thorn yuml
            """
        for (code, name) in zip(UInt32(0xA0)..., latin.split(separator: " ")) {
            names[String(name)] = String(Unicode.Scalar(code)!)
        }
        names["shy"] = ""  // marks where a word may be divided
        return names
    }()
}
