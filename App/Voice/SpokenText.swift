import Foundation

/// Writes out what is written short: "Dr. Watson, 1878" becomes "Doctor Watson, eighteen seventy-eight". Voices learn from
/// texts that have it in full, and don't know the rest.
///
/// Numbers work in every language in which the system can write them as words. All other rules are for English; another
/// language needs its own. The iPhone's own voices do this by themselves.
enum SpokenText {
    static func from(_ text: String, language: String) -> String {
        guard language.hasPrefix("en") else { return numbers(text, language) }
        return numbers(rules.reduce(text) { replace($1.pattern, in: $0, with: $1.write) }, language)
    }

    // MARK: Numbers

    private static let number = try! NSRegularExpression(pattern: "[0-9]+(?:[.,][0-9]+)*")

    /// "306" -> "three hundred six"
    private static func numbers(_ text: String, _ language: String) -> String {
        guard text.contains(where: \.isNumber) else { return text }
        let reader = NumberFormatter()
        reader.locale = Locale(identifier: language)
        reader.numberStyle = .decimal
        let speller = speller(language)
        return replace(number, in: text) { found in
            let digits = found[0]
            // Long numbers and those that start with a zero are read digit by digit, dates and the like part by part.
            let single = digits.count > 12 || (digits.count > 1 && digits.first == "0" && digits.allSatisfy(\.isNumber))
            if !single, let words = reader.number(from: digits).flatMap(speller.string) { return " \(words) " }
            let parts =
                single ? digits.map(String.init) : digits.components(separatedBy: CharacterSet(charactersIn: ".,"))
            return " "
                + parts.compactMap { Int($0) }.compactMap { speller.string(from: $0 as NSNumber) }.joined(
                    separator: " ") + " "
        }
    }

    private static func speller(_ language: String) -> NumberFormatter {
        let speller = NumberFormatter()
        speller.locale = Locale(identifier: language)
        speller.numberStyle = .spellOut
        return speller
    }

    private static func inWords(_ n: Int) -> String { speller("en").string(from: n as NSNumber) ?? "\(n)" }

    /// 21 -> "twenty-first"
    private static func ordinal(_ n: Int) -> String {
        let words = inWords(n)
        let last = words.split { " -".contains($0) }.last.map(String.init) ?? ""
        let odd = [
            "one": "first", "two": "second", "three": "third", "five": "fifth", "eight": "eighth", "nine": "ninth",
            "twelve": "twelfth",
        ]
        return words.dropLast(last.count)
            + (odd[last] ?? (last.hasSuffix("y") ? last.dropLast() + "ieth" : last + "th"))
    }

    /// 1878 -> "eighteen seventy-eight"
    private static func year(_ n: Int) -> String {
        if n / 10 == 200 { return inWords(n) }
        return inWords(n / 100) + (n % 100 == 0 ? " hundred" : (n % 100 < 10 ? " oh " : " ") + inWords(n % 100))
    }

    // MARK: English

    /// Short forms before a full stop that ends no sentence. `TextSegmenter` doesn't cut there either.
    static let short = [
        "Mr": "Mr.", "Mrs": "Mrs.", "Ms": "Ms.", "Messrs": "Messrs.", "Dr": "Doctor", "Prof": "Professor",
        "Rev": "Reverend", "Hon": "Honorable", "Capt": "Captain", "Col": "Colonel", "Gen": "General", "Maj": "Major",
        "Lieut": "Lieutenant", "Lt": "Lieutenant", "Sgt": "Sergeant", "Mme": "Madame", "Mlle": "Mademoiselle",
        "St": "Saint", "Vol": "Volume", "Chap": "Chapter", "Fig": "Figure", "Vs": "versus", "Jan": "January",
        "Feb": "February", "Aug": "August", "Sept": "September", "Oct": "October", "Nov": "November",
        "Dec": "December",
    ]
    private static let months = "January|February|March|April|May|June|July|August|September|October|November|December"
    /// Names of kings, queens and popes: "Henry VIII" is "Henry the eighth", but "Part VIII" is "Part eight".
    private static let rulers =
        "Alexander|Benedict|Catherine|Charles|Christian|Clement|Edward|Elizabeth|Ferdinand|Francis|Frederick|George|Gregory|Henry|"
        + "Innocent|James|John|Leo|Louis|Mary|Napoleon|Nicholas|Paul|Peter|Philip|Pius|Ptolemy|Rameses|Richard|Urban|William"
    private static let romans = [
        "": 0, "I": 1, "II": 2, "III": 3, "IV": 4, "V": 5, "VI": 6, "VII": 7, "VIII": 8, "IX": 9,
        "X": 10, "XX": 20, "XXX": 30, "XL": 40, "L": 50, "LX": 60, "LXX": 70, "LXXX": 80,
    ]
    private static let money = ["$": ("dollar", "dollars"), "£": ("pound", "pounds"), "€": ("euro", "euros")]
    private static let fractions = [
        "½": "a half", "1/2": "a half", "¼": "a quarter", "1/4": "a quarter", "¾": "three quarters",
        "3/4": "three quarters", "⅓": "a third", "1/3": "a third", "⅔": "two thirds", "2/3": "two thirds",
    ]
    /// After a number
    private static let units = [
        "%": "percent", "°": "degrees", "°C": "degrees Celsius", "°F": "degrees Fahrenheit", "km": "kilometers",
        "m": "meters", "cm": "centimeters", "mm": "millimeters", "kg": "kilograms", "g": "grams", "mg": "milligrams",
        "ml": "milliliters", "ft": "feet", "lb": "pounds", "lbs": "pounds", "oz": "ounces", "mph": "miles per hour",
        "km/h": "kilometers per hour",
    ]
    /// Without a vowel, but not to be spelled.
    private static let noises: Set = [
        "MR", "MRS", "HM", "HMM", "MM", "MMM", "SH", "SHH", "SHHH", "PST", "PSST", "BRR", "BRRR", "GRR", "GRRR", "PFFT",
        "TSK", "ZZZ",
    ]

    /// They are used one after another. The digits that they leave are written as words at the end.
    private static let rules: [Rule] = [
        // "W-what?"
        Rule(#"\b(?!d-day)([B-DF-HJ-NP-TV-Zb-df-hj-np-tv-z]{1,2})-(?=[a-z])(?=(?i:\1)[a-z-])"#) { _ in "" },
        // & and Latin
        Rule(#"&c\b\.?"#) { _ in "et cetera" },
        Rule("&") { _ in " and " },
        Rule(#"\bi\.e\."#) { _ in "that is" },
        Rule(#"\be\.g\."#) { _ in "for example" },
        // 3 1/2, ¾
        Rule(#"(\d\s*)?([½¼¾⅓⅔]|(?<![\d/])(?:[123]/4|[12]/3|1/2)(?![\d/]))"#) { found in
            found[1] + (found[1].isEmpty ? "" : " and ") + (fractions[found[2]] ?? found[2])
        },
        // $1,000, $5.50, £2.5 million, and £3 10s. 6d. in old books
        Rule(#"([$£€])\s?(\d+(?:,\d{3})*)(\.\d+)?(\s(?:hundred|thousand|million|billion)\b)?"#) { found in
            let (one, many) = money[found[1]]!
            let cents = found[3].count == 3 && found[4].isEmpty ? String(found[3].dropFirst()) : ""
            let name = found[2] == "1" && found[3].isEmpty && found[4].isEmpty ? one : many
            return "\(found[2])\(cents.isEmpty ? found[3] : "")\(found[4]) \(name)"
                + (cents.isEmpty || cents == "00" ? "" : " \(cents)")
        },
        Rule(#"\b(\d{1,2})\s?s\.(\s\d{1,2})\s?d\b\.?"#) { "\($0[1]) shillings\($0[2]) pence" },
        Rule(#"(?<=pounds?,? )(\d{1,2})\s?s\b\.?"#) { "\($0[1]) shillings" },
        // 50%, 20 km
        Rule(
            #"\b(\d+(?:[.,]\d+)*)\s?(°\s?[CF]\b|km/h\b|[%°]|(?:km|cm|mm|kg|mg|ml|ft|lbs?|oz|mph|m|g)\b(?:\.(?=\s[a-z]))?)"#
        ) { found in
            let unit = units[found[2].filter { !" .".contains($0) }]!
            return "\(found[1]) "
                + (found[1] == "1"
                    ? (unit == "feet"
                        ? "foot" : unit.replacingOccurrences(of: "s$", with: "", options: .regularExpression)) : unit)
        },
        // No. 7, p. 45
        Rule(#"\bNo\.\s?(?=\d)"#) { _ in "number " },
        Rule(#"\bNos\.\s?(?=\d)"#) { _ in "numbers " },
        Rule(#"\bpp?\.\s?(?=\d)"#) { $0[0].hasPrefix("pp") ? "pages " : "page " },
        // Baker St., M. Defarge (but not Robert M. Smith, or M. Smith below a letter), Dr. Watson
        Rule(#"(?<=[A-Z][a-z]{1,20} )St\.(?!\s+[A-Z])"#) { _ in "Street" },
        Rule(#"(?<![A-Z][a-z]{0,20}\s|[A-Z]\.\s?)\bM\.(?=\s[A-Z][a-z])(?!(?<=^M\.)\s\w+\.?$)"#) { _ in "Monsieur" },
        Rule(#"(?i)\b("# + short.keys.joined(separator: "|") + #")\.(?=[\s,]|$)"#) { short[$0[1].capitalized]! },
        // Ph.D., J. P. Morgan, the U.S. army
        Rule(#"\bPh\.?\s?D\b\.?"#) { _ in "P H D" },
        Rule(#"\b([A-Z])\.\s?(?=[A-Z]\.)"#) { letter($0[1]) + " " },
        Rule(#"(?<=^|\b[A-Z]\.?\s?|[A-Z][a-z]{1,20}\s)([A-HJ-Z])\.(?=\s[A-Z][a-z])"#) { letter($0[1]) },
        Rule(#"\b([A-Z])\.(?=,|\s[a-z])"#) { letter($0[1]) },
        // Henry VIII, Chapter XII
        Rule("\\b(\(rulers))\\s(?=[IVX]{2,}\\b|[VX]\\b)(X{0,3})(IX|IV|V?I{0,3})(?![A-Za-z])") {
            "\($0[1]) the \(ordinal(romans[$0[2]]! + romans[$0[3]]!))"
        },
        Rule(#"\b(?=[IVXL]{2,}\b)(XL|L?X{0,3})(IX|IV|V?I{0,3})(?![A-Za-z])"#) {
            inWords(romans[$0[1]]! + romans[$0[2]]!)
        },
        // SCP. With a vowel it could be a word in capitals.
        Rule(#"(?<!')\b([B-DF-HJ-NP-TV-XZ]{2,5})(s?)\b"#) { found in
            if noises.contains(found[1]) { return found[0] }
            return found[1].map(String.init).joined(separator: " ") + (found[2].isEmpty ? "" : "'s")
        },
        // March 4, 4 March, every 4th of March
        Rule("\\b(\(months))\\s(\\d{1,2})(?:st|nd|rd|th|d)?\\b(?![:.,]?\\d)") { "\($0[1]) \(ordinal(Int($0[2])!))" },
        Rule("\\b([Tt]he\\s)?(\\d{1,2})(st|nd|rd|th|d)?\\s(?:of\\s)?(\(months))\\b") { found in
            (found[1].isEmpty && !found[3].isEmpty ? "" : "the ") + "\(ordinal(Int(found[2])!)) of \(found[4])"
        },
        // 21st, and 22d in old books
        Rule(#"\b(\d{1,6})(?:(?i:st|nd|rd|th)|(?<=[23])d(?=\s[a-z]))\b"#) { ordinal(Int($0[1])!) },
        // 1890s, '20s
        Rule(#"'?\b(1\d|20)?([1-9]0)s\b"#) { found in
            let tens =
                inWords(Int(found[2])!).replacingOccurrences(of: "y$", with: "ie", options: .regularExpression) + "s"
            return (Int(found[1]).map(inWords) ?? "") + " " + tens
        },
        Rule(#"\b(1\d)00s\b"#) { inWords(Int($0[1])!) + " hundreds" },
        // 10:30, 5:05
        Rule(#"(?<![\d:])([01]?\d|2[0-4]):([0-5]\d)(?::\d\d)?(?![\d:])(\s?[ap]\.?m\b)?"#) { found in
            let minutes = Int(found[2])!
            let after =
                minutes == 0 ? (found[3].isEmpty ? " o'clock" : "") : (minutes < 10 ? " oh " : " ") + inWords(minutes)
            return inWords(Int(found[1])!) + after + found[3]
        },
        // 1914-1918, 1878
        Rule(#"(?<![\w-])(\d+)-(?=\d+(?![\w-]))"#) { "\($0[1]) to " },
        Rule(#"(?<![\d.,])(1[1-9]\d\d|20\d\d)(?!\d|[.,]\d)"#) { year(Int($0[1])!) },
    ]

    private struct Rule: @unchecked Sendable {
        let pattern: NSRegularExpression
        let write: ([String]) -> String

        init(_ pattern: String, _ write: @escaping ([String]) -> String) {
            self.pattern = try! NSRegularExpression(pattern: pattern)
            self.write = write
        }
    }

    /// The name of a letter. "A" alone would be read as in "a book".
    private static func letter(_ c: String) -> String { c == "A" ? "ay" : c }

    private static func replace(_ pattern: NSRegularExpression, in text: String, with write: ([String]) -> String)
        -> String
    {
        let ns = text as NSString
        var out = ""
        var at = 0
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let groups = (0..<match.numberOfRanges).map {
                match.range(at: $0).location == NSNotFound ? "" : ns.substring(with: match.range(at: $0))
            }
            out += ns.substring(with: NSRange(location: at, length: match.range.location - at)) + write(groups)
            at = NSMaxRange(match.range)
        }
        return out + ns.substring(from: at)
    }
}
