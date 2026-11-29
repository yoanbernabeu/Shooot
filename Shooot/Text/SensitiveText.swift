import CoreGraphics
import Foundation
import NaturalLanguage

/// A line of recognized text and its box, in normalized Vision coordinates (origin at the bottom left).
nonisolated struct TextLine: Sendable {
    var text: String
    var box: CGRect
}

/// Finds personal information in recognized text. Pure logic, no OCR: testable on its own.
nonisolated enum SensitiveText {
    /// A sensitive range (UTF-16) inside one of the input lines.
    struct Match: Equatable, Sendable {
        var line: Int
        var range: NSRange
    }

    static let patterns: [NSRegularExpression] = [
        #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#,                 // email
        #"\b(?:\d[ -]?){13,19}\b"#,                                  // bank card
        #"\b[A-Z]{2}\d{2}(?:[ ]?[A-Z0-9]{4}){3,7}(?:[ ]?[A-Z0-9]{1,4})?\b"#, // IBAN
        #"\+?\d[\d .()-]{7,}\d"#,                                      // phone number
        #"\b[12][ ]?\d{2}[ ]?\d{2}[ ]?(?:\d{2}|2A|2B)[ ]?\d{3}[ ]?\d{3}(?:[ ]?\d{2})?\b"#, // French social security number (NIR)
        #"\b\d{3}[ ]?\d{3}[ ]?\d{3}(?:[ ]?\d{5})?\b"#,              // SIREN / SIRET
        #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#,                              // IPv4 address
        #"\b(?:[0-9a-f]{1,4}:){4,7}[0-9a-f]{1,4}\b"#,                    // IPv6 address
        #"\b(?=[A-Za-z0-9_\-]*\d)(?=[A-Za-z0-9_\-]*[A-Za-z])[A-Za-z0-9_\-]{24,}\b"#, // API token / key
        #"[?&](?:token|key|secret|password|sig|auth)=[^&\s]+"#,           // URL with token
        #"\b(?:0?[1-9]|[12]\d|3[01])[/.-](?:0?[1-9]|1[0-2])[/.-](?:19|20)\d{2}\b"#, // date (of birth)
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// Field labels whose value is a person's name ("Name: Marie Dubois", or the value on the next line).
    private static let nameLabel = try! NSRegularExpression(
        pattern: #"^\s*(?:full name|name|customer|client|contact|author|from|nom complet|nom|prénom|nombre completo|nombre|cliente)\b\s*(?::\s*(.*))?$"#,
        options: [.caseInsensitive]
    )
    /// Two to four capitalized words, letters only: what a name on its own line looks like.
    private static let nameShape = try! NSRegularExpression(
        pattern: #"^\p{Lu}[\p{L}'’.-]+(?:\s+\p{Lu}[\p{L}'’.-]+){1,3}$"#
    )
    /// Two or three capitalized words in a row, inside a line: a possible "First Last" name.
    private static let capitalizedRun = try! NSRegularExpression(
        pattern: #"\b\p{Lu}[\p{Ll}'’-]+(?:[ ]\p{Lu}[\p{Ll}'’-]+){1,2}\b"#
    )
    /// Words the name tagger sometimes mistakes for names.
    private static let notNames: Set<String> = ["i", "i'll", "i'm", "i've", "i'd", "je", "moi", "me", "you", "we", "yo", "tu"]

    static func matches(in lines: [TextLine], customTerms: [String] = []) -> [Match] {
        guard !lines.isEmpty else { return [] }
        // Reading order: top to bottom, then left to right.
        let order = lines.indices.sorted {
            let a = lines[$0].box, b = lines[$1].box
            return abs(a.midY - b.midY) > min(a.height, b.height) / 2 ? a.midY > b.midY : a.minX < b.minX
        }

        // One text for the whole capture, for number patterns. A line that continues the one above it (same left edge,
        // right below) is joined with a space, so a phone number or IBAN wrapped over two lines is
        // still found; otherwise a line break, so numbers from separate columns are never merged.
        var text = ""
        var lined = "" // same offsets, always a line break: for names and addresses
        var spans: [(line: Int, range: NSRange)] = []
        var previous: Int?
        for index in order {
            if let previous {
                text += continues(lines[previous].box, lines[index].box) ? " " : "\n"
                lined += "\n"
            }
            let start = (text as NSString).length
            text += lines[index].text
            lined += lines[index].text
            spans.append((index, NSRange(location: start, length: (lines[index].text as NSString).length)))
            previous = index
        }

        var found: [NSRange] = []
        let full = NSRange(location: 0, length: (text as NSString).length)
        for pattern in customPatterns(customTerms) + patterns {
            found += pattern.matches(in: text, range: full).map(\.range)
        }
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue) {
            found += detector.matches(in: lined, range: full).map(\.range)
        }
        found += names(in: lined)
        found += labelledNames(in: lines, order: order, spans: spans)

        // Back to each line.
        var result: [Match] = []
        for range in found {
            for span in spans {
                let overlap = NSIntersectionRange(range, span.range)
                guard overlap.length > 0 else { continue }
                let local = NSRange(location: overlap.location - span.range.location, length: overlap.length)
                let match = Match(line: span.line, range: local)
                if !result.contains(match) { result.append(match) }
            }
        }
        return result
    }

    /// `below` continues `above`: same left edge (within a line height) and right under it.
    static func continues(_ above: CGRect, _ below: CGRect) -> Bool {
        let height = max(above.height, below.height)
        let gap = above.minY - below.maxY
        return gap > -height / 2 && gap < height * 1.2 && abs(above.minX - below.minX) < height * 1.5
    }

    private static func customPatterns(_ terms: [String]) -> [NSRegularExpression] {
        terms.compactMap { term in
            let trimmed = term.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let pattern = trimmed.hasPrefix("re:") ? String(trimmed.dropFirst(3)) : NSRegularExpression.escapedPattern(for: trimmed)
            return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }
    }

    /// People's names found by Apple's linguistic tagger (fully local), minus pronouns and short words.
    private static func names(in text: String) -> [NSRange] {
        var ranges: [NSRange] = []
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            if tag == .personalName, isPlausibleName(String(text[range])) {
                ranges.append(NSRange(range, in: text))
            }
            return true
        }
        // The tagger's model for the text's language may not be installed on this Mac: confirm
        // capitalized runs ("Marie Dubois") with the English model, inside a neutral sentence.
        let nsText = text as NSString
        for match in capitalizedRun.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        where !ranges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
            if taggerSeesName(nsText.substring(with: match.range)) { ranges.append(match.range) }
        }
        return ranges
    }

    /// Names the tagger misses for lack of context: the value of a "Name" field, and lines that are
    /// only a name (a message author, a signature), confirmed by the tagger inside a sentence.
    private static func labelledNames(in lines: [TextLine], order: [Int], spans: [(line: Int, range: NSRange)]) -> [NSRange] {
        var ranges: [NSRange] = []
        for (position, index) in order.enumerated() {
            let line = lines[index].text
            let lineRange = NSRange(location: 0, length: (line as NSString).length)
            let span = spans[position].range
            if let label = nameLabel.firstMatch(in: line, range: lineRange) {
                let value = label.range(at: 1)
                if value.location != NSNotFound, value.length > 0 {
                    ranges.append(NSRange(location: span.location + value.location, length: value.length))
                } else if position + 1 < order.count {
                    let next = order[position + 1]
                    let nextText = lines[next].text.trimmingCharacters(in: .whitespaces)
                    if continues(lines[index].box, lines[next].box), looksLikeName(nextText) {
                        ranges.append(spans[position + 1].range)
                    }
                }
            } else if looksLikeName(line.trimmingCharacters(in: .whitespaces)), taggerSeesName(line) {
                ranges.append(span)
            }
        }
        return ranges
    }

    private static func looksLikeName(_ text: String) -> Bool {
        nameShape.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// Puts the line in a sentence ("I met Marie Dubois yesterday.") so the tagger has context.
    private static func taggerSeesName(_ line: String) -> Bool {
        let prefix = "I met "
        let sentence = prefix + line.trimmingCharacters(in: .whitespaces) + " yesterday."
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = sentence
        let first = sentence.index(sentence.startIndex, offsetBy: prefix.count)
        let (tag, _) = tagger.tag(at: first, unit: .word, scheme: .nameType)
        return tag == .personalName
    }

    private static func isPlausibleName(_ word: String) -> Bool {
        let normalized = word.lowercased().replacingOccurrences(of: "’", with: "'")
        // Contractions ("I'll", "I'm", OCR's "I'l", French "J'ai") are never names.
        let contraction = normalized.hasPrefix("i'") || normalized.hasPrefix("j'")
        return normalized.count >= 3 && !contraction && !notNames.contains(normalized) && word.first?.isUppercase == true
    }
}
