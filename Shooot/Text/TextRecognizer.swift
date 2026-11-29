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
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            let request = VNRecognizeTextRequest { request, _ in
                let candidates = (request.results as? [VNRecognizedTextObservation] ?? [])
                    .compactMap { observation in observation.topCandidates(1).first.map { (observation.boundingBox, $0) } }
                let lines = candidates.map { TextLine(text: $0.1.string, box: $0.0) }
                var regions: [CGRect] = []
                for match in SensitiveText.matches(in: lines, customTerms: customTerms) {
                    let candidate = candidates[match.line].1
                    guard let range = Range(match.range, in: candidate.string),
                          let box = try? candidate.boundingBox(for: range)?.boundingBox
                    else { continue }
                    // Several detectors can find the same area: merge the overlapping ones.
                    if let index = regions.firstIndex(where: { $0.intersects(box) }) {
                        regions[index] = regions[index].union(box)
                    } else {
                        regions.append(box)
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
