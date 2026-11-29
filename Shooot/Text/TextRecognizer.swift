import CoreGraphics
import Foundation
import NaturalLanguage
import Vision

/// Text and code recognition, fully on-device.
/// Resumes a continuation only once, even if Vision calls the handler
/// and then throws an error (or throws without calling it).
nonisolated final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) { self.continuation = continuation }

    func resume(_ value: T) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}

nonisolated enum TextRecognizer {
    struct Result: Sendable {
        var text: String
        var codes: [String]

        var isEmpty: Bool { text.isEmpty && codes.isEmpty }
    }

    @concurrent static func recognize(in image: CGImage) async -> Result {
        async let text = recognizeText(in: image)
        async let codes = detectCodes(in: image)
        return await Result(text: text, codes: codes)
    }

    @concurrent static func recognizeText(in image: CGImage) async -> String {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            let request = VNRecognizeTextRequest { request, _ in
                let lines = (request.results as? [VNRecognizedTextObservation] ?? [])
                    .compactMap { $0.topCandidates(1).first?.string }
                once.resume(lines.joined(separator: "\n"))
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            do {
                try VNImageRequestHandler(cgImage: image).perform([request])
            } catch {
                once.resume("")
            }
        }
    }

    /// Sensitive text areas (emails, cards, IBANs, phone numbers, addresses, names), in normalized Vision coordinates.
    @concurrent static func sensitiveRegions(in image: CGImage, customTerms: [String] = []) async -> [CGRect] {
        let custom = customTerms.compactMap { term -> NSRegularExpression? in
            let trimmed = term.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let pattern = trimmed.hasPrefix("re:") ? String(trimmed.dropFirst(3)) : NSRegularExpression.escapedPattern(for: trimmed)
            return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }
        let patterns = custom + [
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

        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue)
        let tagger = NLTagger(tagSchemes: [.nameType])
        return await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            let request = VNRecognizeTextRequest { request, _ in
                var regions: [CGRect] = []
                func add(_ rect: CGRect) {
                    // Several detectors can find the same area: merge the overlapping ones.
                    if let index = regions.firstIndex(where: { $0.intersects(rect) }) {
                        regions[index] = regions[index].union(rect)
                    } else {
                        regions.append(rect)
                    }
                }
                let observations = request.results as? [VNRecognizedTextObservation] ?? []

                // Multi-line addresses: detect on the full text, then redact every affected line.
                let lines = observations
                    .compactMap { observation in observation.topCandidates(1).first.map { (observation.boundingBox, $0) } }
                    .sorted { $0.0.maxY > $1.0.maxY }
                var joined = ""
                var spans: [(range: Range<Int>, candidate: VNRecognizedText)] = []
                for (_, candidate) in lines {
                    let start = joined.utf16.count
                    joined += candidate.string + "\n"
                    spans.append((start..<(start + candidate.string.utf16.count), candidate))
                }
                if let detector {
                    for match in detector.matches(in: joined, range: NSRange(location: 0, length: joined.utf16.count)) {
                        let matched = match.range.location..<(match.range.location + match.range.length)
                        for span in spans where span.range.overlaps(matched) {
                            let local = max(matched.lowerBound, span.range.lowerBound) - span.range.lowerBound
                            let length = min(matched.upperBound, span.range.upperBound) - span.range.lowerBound - local
                            let text = span.candidate.string
                            guard length > 0,
                                  let range = Range(NSRange(location: local, length: length), in: text),
                                  let box = try? span.candidate.boundingBox(for: range)
                            else { continue }
                            add(box.boundingBox)
                        }
                    }
                }

                for observation in observations {
                    guard let candidate = observation.topCandidates(1).first else { continue }
                    let text = candidate.string
                    let fullRange = NSRange(text.startIndex..., in: text)
                    var ranges: [Range<String.Index>] = []
                    for pattern in patterns {
                        ranges += pattern.matches(in: text, range: fullRange).compactMap { Range($0.range, in: text) }
                    }
                    // People's names (linguistic analysis, fully local).
                    tagger.string = text
                    tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                                         options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
                        if tag == .personalName { ranges.append(range) }
                        return true
                    }
                    for range in ranges {
                        guard let box = try? candidate.boundingBox(for: range) else { continue }
                        add(box.boundingBox)
                    }
                }
                once.resume(regions)
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["fr-FR", "en-US"]
            do {
                try VNImageRequestHandler(cgImage: image).perform([request])
            } catch {
                once.resume([])
            }
        }
    }

    @concurrent static func detectCodes(in image: CGImage) async -> [String] {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            let request = VNDetectBarcodesRequest { request, _ in
                let payloads = (request.results as? [VNBarcodeObservation] ?? []).compactMap(\.payloadStringValue)
                once.resume(payloads)
            }
            do {
                try VNImageRequestHandler(cgImage: image).perform([request])
            } catch {
                once.resume([])
            }
        }
    }
}
