import CoreGraphics
import Foundation
import Vision

/// Recognized text payload extracted from an image via Apple's offline Vision framework.
public struct OCRResult: Sendable, Equatable {
    public let fullText: String
    public let lines: [String]

    public init(fullText: String, lines: [String]) {
        self.fullText = fullText
        self.lines = lines
    }
}

/// Offline on-device OCR service backed by `VNRecognizeTextRequest` (Chinese Simplified/Traditional + English).
public enum VisionOCRService {
    public static func recognizeText(in image: CGImage) async throws -> OCRResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = .accurate
                    request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
                    request.usesLanguageCorrection = true

                    let handler = VNImageRequestHandler(cgImage: image, options: [:])
                    try handler.perform([request])

                    let observations = request.results ?? []
                    let lines = observations.compactMap { observation -> String? in
                        guard let candidate = observation.topCandidates(1).first?.string else {
                            return nil
                        }
                        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                        return trimmed.isEmpty ? nil : trimmed
                    }
                    let fullText = lines.joined(separator: "\n")
                    continuation.resume(returning: OCRResult(fullText: fullText, lines: lines))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
