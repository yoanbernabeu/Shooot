import AppKit
import Testing

/// Automatic detection of personal information (Vision OCR + patterns + NSDataDetector + NLTagger).
/// Each line is drawn into an image; we check which lines get a redaction area.
@Suite struct SensitiveTextTests {
    static let lineHeight = 40, top = 20, fontSize: CGFloat = 22

    /// Indices of the lines covered by at least one detected area.
    static func maskedLines(_ lines: [String], customTerms: [String] = []) async -> Set<Int> {
        let size = NSSize(width: 900, height: top * 2 + lines.count * lineHeight)
        let image = NSImage(size: size, flipped: true) { rect in
            NSColor.white.setFill()
            rect.fill()
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.black]
            for (i, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 20, y: top + i * lineHeight), withAttributes: attrs)
            }
            return true
        }
        let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let regions = await TextRecognizer.sensitiveRegions(in: cg, customTerms: customTerms)
        var hit = Set<Int>()
        for (i, _) in lines.enumerated() {
            // Vertical band of the line, in normalized Vision coordinates (origin at bottom), slightly shrunk.
            let lineTop = CGFloat(top + i * lineHeight + 6), lineBottom = CGFloat(top + i * lineHeight + 26)
            let band = CGRect(x: 0, y: 1 - lineBottom / size.height, width: 1, height: (lineBottom - lineTop) / size.height)
            if regions.contains(where: { $0.intersects(band) }) { hit.insert(i) }
        }
        return hit
    }

    static func check(_ cases: [(String, Bool)], customTerms: [String] = []) async {
        let hit = await maskedLines(cases.map(\.0), customTerms: customTerms)
        for (i, (line, sensitive)) in cases.enumerated() {
            #expect(hit.contains(i) == sensitive, "\(sensitive ? "should be masked" : "should stay visible"): \(line)")
        }
    }

    @Test func emailCardIbanPhone() async {
        await Self.check([
            ("Client : jean.dupont@gmail.com", true),
            ("Carte : 4970 1234 5678 9012", true),
            ("IBAN : FR76 3000 6000 0112 3456 7890 189", true),
            ("Téléphone : +33 6 12 34 56 78", true),
            ("Merci pour votre retour rapide.", false),
        ])
    }

    @Test func personNameAndTwoLineFrenchAddress() async {
        await Self.check([
            ("Bonjour, je suis Marie Dubois, cliente depuis 2019.", true),
            ("12 rue de la Paix", true),
            ("75002 Paris", true),
            ("Commande validée, merci pour votre patience.", false),
        ])
    }

    @Test func identifiersAndSecrets() async {
        await Self.check([
            ("Serveur : 192.168.10.42", true),
            ("SIRET : 732 829 320 00074", true),
            ("N° sécu : 1 85 05 78 006 084 36", true),
            ("Jeton : 9f8a7b6c5d4e3f2a1b0c9d8e7fa1b2", true),
            ("Né le 14/07/1985", true),
            ("Merci pour votre retour rapide.", false),
        ])
    }

    @Test func customTerms() async {
        let lines = [("projet orchidee interne", true), ("ticket ref-4711 ouvert", true), ("rien à signaler ici", false)]
        await Self.check(lines, customTerms: ["Orchidee", "re:ref-\\d{4}", "   "])
        // Without custom terms, these neutral lines stay visible.
        await Self.check(lines.map { ($0.0, false) })
    }
}
