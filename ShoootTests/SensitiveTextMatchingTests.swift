import CoreGraphics
import Foundation
import Testing

/// Detection on recognized lines, without OCR: geometry and wording exactly as in a support ticket.
@Suite struct SensitiveTextMatchingTests {
    /// A line at a given row and column (normalized coordinates, row 0 at the top).
    static func line(_ text: String, row: Double, x: Double = 0.1) -> TextLine {
        let height = 0.03
        return TextLine(text: text, box: CGRect(x: x, y: 0.95 - row * 0.04 - height, width: 0.6, height: height))
    }

    /// Hidden text of each line, for readable expectations.
    static func hidden(_ lines: [TextLine], terms: [String] = []) -> [String] {
        SensitiveText.matches(in: lines, customTerms: terms).map { match in
            (lines[match.line].text as NSString).substring(with: match.range)
        }
    }

    @Test func phoneWrappedOverTwoLinesIsHidden() {
        let lines = [
            Self.line("If it helps, call me back on +33 6 12", row: 0),
            Self.line("34 56 78 anytime.", row: 1),
        ]
        let hidden = Self.hidden(lines)
        #expect(hidden.contains("+33 6 12"))
        #expect(hidden.contains("34 56 78"))
    }

    @Test func ibanWrappedOverTwoLinesIsHidden() {
        let lines = [
            Self.line("Charge my account FR76 3000 6000", row: 0),
            Self.line("0112 3456 7890 189 please.", row: 1),
        ]
        let hidden = Self.hidden(lines)
        #expect(hidden.contains { $0.hasPrefix("FR76") })
        #expect(hidden.contains { $0.hasPrefix("0112") })
    }

    @Test func numbersInSeparateColumnsAreNotJoined() {
        let lines = [
            Self.line("Room 12 34", row: 0, x: 0.05),
            Self.line("56 78 90", row: 0, x: 0.6),
        ]
        #expect(Self.hidden(lines).isEmpty)
    }

    @Test func nameAloneOnItsLineIsHidden() {
        let lines = [
            Self.line("Marie Dubois", row: 0),
            Self.line("Today at 09:12", row: 1),
            Self.line("Hi, I tried to pay three times this morning.", row: 2),
        ]
        #expect(Self.hidden(lines).contains("Marie Dubois"))
    }

    @Test func nameFieldValueIsHidden() {
        let below = [Self.line("Name", row: 0), Self.line("Marie Dubois", row: 1)]
        #expect(Self.hidden(below).contains("Marie Dubois"))
        let inline = [Self.line("Nom : Jean Martin", row: 0)]
        #expect(Self.hidden(inline).contains("Jean Martin"))
    }

    @Test func pronounsAreNotNames() {
        let lines = [Self.line("Thanks Marie, I'll get back to you within the hour.", row: 0)]
        let hidden = Self.hidden(lines)
        #expect(hidden.contains("Marie"))
        #expect(!hidden.contains { $0.contains("I'll") || $0 == "I" })
    }

    @Test func ocrMisreadContractionsAreNotNames() {
        // Vision sometimes reads "I'll" as "I'l".
        let lines = [Self.line("Thanks Marie, I'm looking into it. I'l get back to you.", row: 0)]
        let hidden = Self.hidden(lines)
        #expect(hidden == ["Marie"])
    }

    @Test func ordinaryTextStaysVisible() {
        let lines = [
            Self.line("Payment failed on checkout", row: 0),
            Self.line("Top Plans", row: 1),
            Self.line("Support Team", row: 2),
            Self.line("Thanks for the quick reply.", row: 3),
            Self.line("Customers", row: 4),
            Self.line("Contact sales", row: 5),
        ]
        #expect(Self.hidden(lines).isEmpty)
    }
}
