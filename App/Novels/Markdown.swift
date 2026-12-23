import Foundation

/// Reads the chapters in a folder of novels, which are Markdown files.
enum Markdown {
    /// The paragraphs of a chapter without its title, and with stars around what is in italics or bold, as
    /// `Chapter.paragraphs` has it. Headings and the lines of lists count as paragraphs; pictures are left out.
    /// - Parameter title: the first paragraph is left out if it is this, even if it isn't marked as a heading.
    static func paragraphs(_ text: String, title: String) -> [String] {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
        guard let parsed = try? AttributedString(markdown: tidy(text), options: options) else { return [] }
        var out: [String] = []
        for (number, block) in parsed.runs[\.presentationIntent].enumerated() {
            let kinds = block.0?.components.map(\.kind) ?? []
            let line = line(parsed[block.1], kinds)
            let isTitle =
                number == 0 && (line == title || kinds.contains { if case .header = $0 { true } else { false } })
            if !line.isEmpty, !isTitle { out.append(line) }
        }
        return out
    }

    private static func line(_ text: AttributedSubstring, _ kinds: [PresentationIntent.Kind]) -> String {
        if kinds.first == .thematicBreak { return "* * *" }
        var out = ""
        var isEmphasized = false
        for run in text.runs where run.imageURL == nil {
            let intent = run.inlinePresentationIntent ?? []
            let words = String(text[run.range].characters)
            if intent.contains(.inlineHTML) {
                if words.lowercased().hasPrefix("<br") { out += "\n" }
                continue
            }
            if !intent.isDisjoint(with: [.emphasized, .stronglyEmphasized]) != isEmphasized {
                out += "*"
                isEmphasized.toggle()
            }
            out += intent.contains(.blockHTML) ? HTML.line(words) : words.replacingOccurrences(of: "*", with: "")
        }
        if isEmphasized { out += "*" }
        // "1984. It was a cold day" looks like the entry of a list.
        if kinds.contains(.orderedList), case .listItem(let number)? = kinds.dropFirst().first {
            out = "\(number). " + out
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Novels are often written with less care for the rules of Markdown.
    private static func tidy(_ text: String) -> String {
        var out = text.replacingOccurrences(of: "\r\n", with: "\n")
        // FEFF is an invisible sign that some editors put at the start. What stands between two lines of --- after it is
        // for the programs that make websites.
        out = out.replacingOccurrences(
            of: "\\A[\\s\\uFEFF]*(?:---\n(?s:.*?)\n---\n\\s*)?", with: "", options: .regularExpression)
        // Four spaces before a line would make it computer code.
        out = out.replacingOccurrences(of: "(?m)^[ \t]+", with: "", options: .regularExpression)
        // Without empty lines, every line is a paragraph.
        let afterTitle = out.drop { $0 != "\n" }.trimmingCharacters(in: .whitespacesAndNewlines)
        guard afterTitle.contains("\n\n") else { return out.replacingOccurrences(of: "\n", with: "\n\n") }
        // A line of --- would make a heading of the paragraph right above it.
        return out.replacingOccurrences(of: "\n(?=-{3,}[ \t]*(?:\n|$))", with: "\n\n", options: .regularExpression)
    }
}
