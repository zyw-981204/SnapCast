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

/// A single recognized text region with its Vision normalized bottom-left bounding box (`[0, 1] x [0, 1]`).
public struct OCRTextBox: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let text: String
    /// Vision normalized coordinates (origin at bottom-left, range `0...1`, matching AppKit Y-up orientation).
    public let normalizedRect: CGRect
    public let confidence: Float

    public init(
        id: UUID = UUID(),
        text: String,
        normalizedRect: CGRect,
        confidence: Float = 1.0
    ) {
        self.id = id
        self.text = text
        self.normalizedRect = normalizedRect.standardized
        self.confidence = min(max(confidence, 0.0), 1.0)
    }
}

/// Detailed offline OCR result preserving line-level and word-level normalized bounding boxes
/// so Universal (`arm64` + `x86_64`) inline text selection works identically across Apple Silicon and Intel.
public struct DetailedOCRResult: Sendable, Equatable {
    public let fullText: String
    public let lines: [String]
    /// Line-level normalized bounding boxes in reading order (top-to-bottom, left-to-right).
    public let boxes: [OCRTextBox]
    /// Fine-grained word/token normalized bounding boxes in reading order.
    public let wordBoxes: [OCRTextBox]

    public init(
        fullText: String,
        lines: [String],
        boxes: [OCRTextBox],
        wordBoxes: [OCRTextBox] = []
    ) {
        self.fullText = fullText
        self.lines = lines
        self.boxes = boxes
        self.wordBoxes = wordBoxes
    }
}

/// Offline on-device OCR service backed by `VNRecognizeTextRequest` (Chinese Simplified/Traditional + English).
public enum VisionOCRService {
    public static func recognizeText(in image: CGImage) async throws -> OCRResult {
        let detailed = try await recognizeDetailed(in: image, usesLanguageCorrection: true)
        return OCRResult(fullText: detailed.fullText, lines: detailed.lines)
    }

    /// Performs offline OCR returning full text, lines, line-level bounding boxes (`boxes`),
    /// and word/token bounding boxes (`wordBoxes`) in Vision normalized bottom-left coordinates.
    public static func recognizeDetailed(
        in image: CGImage,
        usesLanguageCorrection: Bool = true
    ) async throws -> DetailedOCRResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = .accurate
                    request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
                    request.usesLanguageCorrection = usesLanguageCorrection

                    let handler = VNImageRequestHandler(cgImage: image, options: [:])
                    try handler.perform([request])

                    let observations = (request.results ?? []).sorted { lhs, rhs in
                        // Reading order in Vision bottom-left coords: higher midY (top) first, then lower minX (left)
                        let yDiff = lhs.boundingBox.midY - rhs.boundingBox.midY
                        let avgH = max(0.005, (lhs.boundingBox.height + rhs.boundingBox.height) * 0.5)
                        if abs(yDiff) > avgH * 0.45 {
                            return lhs.boundingBox.midY > rhs.boundingBox.midY
                        }
                        return lhs.boundingBox.minX < rhs.boundingBox.minX
                    }

                    var lines: [String] = []
                    var lineBoxes: [OCRTextBox] = []
                    var wordBoxes: [OCRTextBox] = []
                    lines.reserveCapacity(observations.count)
                    lineBoxes.reserveCapacity(observations.count)

                    for observation in observations {
                        guard let candidate = observation.topCandidates(1).first else { continue }
                        let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { continue }

                        lines.append(trimmed)
                        lineBoxes.append(
                            OCRTextBox(
                                text: trimmed,
                                normalizedRect: observation.boundingBox,
                                confidence: Float(candidate.confidence)
                            )
                        )

                        // Extract non-whitespace token boxes for word-level granularity
                        let rawString = candidate.string
                        var idx = rawString.startIndex
                        while idx < rawString.endIndex {
                            while idx < rawString.endIndex && rawString[idx].isWhitespace {
                                idx = rawString.index(after: idx)
                            }
                            let start = idx
                            while idx < rawString.endIndex && !rawString[idx].isWhitespace {
                                idx = rawString.index(after: idx)
                            }
                            if start < idx {
                                let tokenRange = start..<idx
                                let tokenText = String(rawString[tokenRange])
                                let rect: CGRect
                                if let box = try? candidate.boundingBox(for: tokenRange) {
                                    rect = box.boundingBox
                                } else {
                                    rect = observation.boundingBox
                                }
                                wordBoxes.append(
                                    OCRTextBox(
                                        text: tokenText,
                                        normalizedRect: rect,
                                        confidence: Float(candidate.confidence)
                                    )
                                )
                            }
                        }
                    }

                    let fullText = lines.joined(separator: "\n")
                    continuation.resume(
                        returning: DetailedOCRResult(
                            fullText: fullText,
                            lines: lines,
                            boxes: lineBoxes,
                            wordBoxes: wordBoxes
                        )
                    )
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
