import CoreGraphics
import Foundation
import Vision

/// Tier 3b zero-permission async Vision scanner that extracts structural rectangles
/// (embedded photos, charts, slides, cards) and clustered text paragraphs from a frozen display `CGImage`.
public enum VisionBoundaryScanner {

    /// Scans `cgImage` asynchronously off the main actor for axis-aligned UI rectangles and
    /// grouped text blocks, returning candidates in screen-local AppKit coordinates (bottom-left origin).
    public static func scanStructuralRects(
        in cgImage: CGImage,
        screenSize: CGSize
    ) async -> [BoundaryCandidate] {
        guard screenSize.width >= 32, screenSize.height >= 32,
              cgImage.width >= 32, cgImage.height >= 32
        else {
            return []
        }

        if Task.isCancelled { return [] }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                if Task.isCancelled {
                    continuation.resume(returning: [])
                    return
                }

                let rectRequest = VNDetectRectanglesRequest()
                rectRequest.maximumObservations = 24
                rectRequest.minimumConfidence = 0.65
                rectRequest.minimumAspectRatio = 0.08
                rectRequest.maximumAspectRatio = 1.0
                rectRequest.minimumSize = 0.03
                rectRequest.quadratureTolerance = 8.0

                let textRequest = VNDetectTextRectanglesRequest()
                textRequest.reportCharacterBoxes = false

                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([rectRequest, textRequest])
                } catch {
                    continuation.resume(returning: [])
                    return
                }

                if Task.isCancelled {
                    continuation.resume(returning: [])
                    return
                }

                var results: [BoundaryCandidate] = []
                results.reserveCapacity(32)

                let sw = screenSize.width
                let sh = screenSize.height
                let fullBounds = CGRect(origin: .zero, size: screenSize)

                // 1. Structural rectangles (Vision normalized coords are already bottom-left origin!)
                for obs in rectRequest.results ?? [] {
                    let norm = obs.boundingBox
                    let rect = CGRect(
                        x: (norm.minX * sw).rounded(),
                        y: (norm.minY * sh).rounded(),
                        width: (norm.width * sw).rounded(),
                        height: (norm.height * sh).rounded()
                    )
                    let clamped = CoordinateMapper.clampRect(rect, to: fullBounds)
                    guard clamped.width >= 24, clamped.height >= 24 else { continue }
                    // Exclude full-screen false positives
                    if clamped.width >= sw - 8 && clamped.height >= sh - 8 { continue }

                    results.append(
                        BoundaryCandidate(
                            rectLocal: clamped,
                            source: .visionRect,
                            roleLabel: "图像区域",
                            confidence: Float(obs.confidence)
                        )
                    )
                }

                // 2. Cluster individual text lines into coherent paragraph / message blocks
                let textBoxes: [CGRect] = (textRequest.results ?? []).compactMap { obs in
                    let norm = obs.boundingBox
                    let rect = CGRect(
                        x: norm.minX * sw,
                        y: norm.minY * sh,
                        width: norm.width * sw,
                        height: norm.height * sh
                    )
                    let clamped = CoordinateMapper.clampRect(rect, to: fullBounds)
                    guard clamped.width >= 16, clamped.height >= 8 else { return nil }
                    return clamped
                }

                let clusteredBlocks = clusterTextBlocks(textBoxes, within: fullBounds)
                for block in clusteredBlocks {
                    guard block.width >= 36, block.height >= 22 else { continue }
                    results.append(
                        BoundaryCandidate(
                            rectLocal: block,
                            source: .visionRect,
                            roleLabel: "文本块",
                            confidence: 0.76
                        )
                    )
                }

                continuation.resume(returning: results)
            }
        }
    }

    /// Groups nearby text-line bounding boxes into paragraph / code / chat-message blocks.
    internal static func clusterTextBlocks(_ lineBoxes: [CGRect], within bounds: CGRect) -> [CGRect] {
        guard !lineBoxes.isEmpty else { return [] }

        // Sort top-to-bottom (highest maxY first in AppKit bottom-left coordinates), then left-to-right
        let sorted = lineBoxes.sorted { lhs, rhs in
            if abs(lhs.midY - rhs.midY) > 6 {
                return lhs.midY > rhs.midY
            }
            return lhs.minX < rhs.minX
        }

        struct Cluster {
            var rect: CGRect
            var avgLineHeight: CGFloat
            var lineCount: Int
        }

        var clusters: [Cluster] = []
        clusters.reserveCapacity(sorted.count / 2 + 1)

        for box in sorted {
            var mergedIndex: Int?
            for idx in clusters.indices {
                let c = clusters[idx]
                let maxLineH = max(c.avgLineHeight, box.height)
                let verticalGap: CGFloat
                if box.maxY < c.rect.minY {
                    verticalGap = c.rect.minY - box.maxY
                } else if c.rect.maxY < box.minY {
                    verticalGap = box.minY - c.rect.maxY
                } else {
                    verticalGap = 0
                }

                let horizontalOverlap = min(c.rect.maxX, box.maxX) - max(c.rect.minX, box.minX)
                let horizontalGap = max(0, -horizontalOverlap)
                let minWidth = max(1, min(c.rect.width, box.width))
                let overlapRatio = horizontalOverlap / minWidth

                let sameLineMerge = verticalGap <= maxLineH * 0.35 && horizontalGap <= maxLineH * 1.5
                let nextLineMerge = verticalGap <= maxLineH * 1.55
                    && (overlapRatio >= 0.25 || abs(c.rect.minX - box.minX) <= 28)

                if sameLineMerge || nextLineMerge {
                    mergedIndex = idx
                    break
                }
            }

            if let idx = mergedIndex {
                let prev = clusters[idx]
                let newCount = prev.lineCount + 1
                let newAvgH = (prev.avgLineHeight * CGFloat(prev.lineCount) + box.height) / CGFloat(newCount)
                clusters[idx] = Cluster(
                    rect: prev.rect.union(box),
                    avgLineHeight: newAvgH,
                    lineCount: newCount
                )
            } else {
                clusters.append(Cluster(rect: box, avgLineHeight: box.height, lineCount: 1))
            }
        }

        // Pad paragraph blocks slightly (`4pt`) so snapping looks natural around text glyphs
        return clusters
            .filter { $0.lineCount >= 2 || ($0.rect.width >= 80 && $0.rect.height >= 20) }
            .map { cluster in
                let padded = cluster.rect.insetBy(dx: -4, dy: -3).integral
                return CoordinateMapper.clampRect(padded, to: bounds)
            }
    }
}
