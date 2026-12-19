import CoreGraphics
import Foundation
import Vision

/// Decoded QR code payload & normalized bottom-left Vision bounding box.
public struct QRDetectionResult: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let payload: String
    public let isURL: Bool
    public let normalizedRect: CGRect

    public init(
        id: UUID = UUID(),
        payload: String,
        isURL: Bool,
        normalizedRect: CGRect
    ) {
        self.id = id
        self.payload = payload
        self.isURL = isURL
        self.normalizedRect = normalizedRect.standardized
    }
}

/// Offline Apple Vision QR code detector (`VNDetectBarcodesRequest`, `.qr` symbology).
public enum QRCodeDetector {
    /// Scans `image` asynchronously off the main thread for QR codes.
    public static func detect(in image: CGImage) async throws -> [QRDetectionResult] {
        guard image.width >= 16, image.height >= 16 else { return [] }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let request = VNDetectBarcodesRequest()
                    request.symbologies = [.qr]

                    let handler = VNImageRequestHandler(cgImage: image, options: [:])
                    try handler.perform([request])

                    var results: [QRDetectionResult] = []
                    for observation in request.results ?? [] {
                        guard let raw = observation.payloadStringValue else { continue }
                        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { continue }

                        // Deduplicate identical payloads emitted from overlapping observations
                        if results.contains(where: { $0.payload == trimmed }) {
                            continue
                        }

                        results.append(
                            QRDetectionResult(
                                payload: trimmed,
                                isURL: isActionableURL(trimmed),
                                normalizedRect: observation.boundingBox
                            )
                        )
                    }

                    continuation.resume(returning: results)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func isActionableURL(_ payload: String) -> Bool {
        guard let url = URL(string: payload), let scheme = url.scheme?.lowercased() else {
            return false
        }
        switch scheme {
        case "http", "https", "ftp":
            return !(url.host?.isEmpty ?? true)
        case "mailto", "tel":
            return payload.count > scheme.count + 2
        default:
            return false
        }
    }
}

/// Thread-safe persistent ring-buffer storing the most recently sampled eyedropper colors.
public final class ColorHistoryStore: @unchecked Sendable {
    public static let shared = ColorHistoryStore()

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let key: String
    public let maxEntries: Int

    public init(
        defaults: UserDefaults = .standard,
        key: String = "SnapCastColorHistory",
        maxEntries: Int = 12
    ) {
        self.defaults = defaults
        self.key = key
        self.maxEntries = max(1, maxEntries)
    }

    /// Loads recorded colors ordered newest-first.
    public func load() -> [RGBAColor] {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()
    }

    /// Records `color` at the front of history, deduplicating by `#HEX` and capping at `maxEntries`.
    public func record(_ color: RGBAColor) {
        lock.lock()
        defer { lock.unlock() }
        var items = loadLocked()
        let targetHex = color.hexString.uppercased()
        items.removeAll { $0.hexString.uppercased() == targetHex }
        items.insert(color, at: 0)
        if items.count > maxEntries {
            items = Array(items.prefix(maxEntries))
        }
        if let encoded = try? JSONEncoder().encode(items) {
            defaults.set(encoded, forKey: key)
        }
    }

    /// Clears all persisted color history entries.
    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: key)
    }

    /// Formats `color` as CSS-style `"rgb(r, g, b)"`.
    public static func rgbString(for color: RGBAColor) -> String {
        let r = min(max(Int((color.r * 255.0).rounded()), 0), 255)
        let g = min(max(Int((color.g * 255.0).rounded()), 0), 255)
        let b = min(max(Int((color.b * 255.0).rounded()), 0), 255)
        return "rgb(\(r), \(g), \(b))"
    }

    private func loadLocked() -> [RGBAColor] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([RGBAColor].self, from: data)
        else {
            return []
        }
        return Array(decoded.prefix(maxEntries))
    }
}
