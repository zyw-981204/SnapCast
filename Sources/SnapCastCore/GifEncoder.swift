import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Errors thrown by `GifFrameEncoder`.
public enum GifEncoderError: Error, LocalizedError, Sendable {
    case alreadyFinalized
    case noFramesAppended
    case failedToSpoolFrame
    case cannotCreateDestination(URL)
    case finalizationFailed(URL)

    public var errorDescription: String? {
        switch self {
        case .alreadyFinalized:
            return "GIF encoder has already been finalized."
        case .noFramesAppended:
            return "Cannot finalize GIF with zero frames."
        case .failedToSpoolFrame:
            return "Failed to encode intermediate GIF frame."
        case .cannotCreateDestination(let url):
            return "Cannot create GIF image destination at \(url.path)."
        case .finalizationFailed(let url):
            return "Failed to finalize GIF file at \(url.path)."
        }
    }
}

/// Native `ImageIO` animated GIF encoder supporting proportional downscaling, infinite looping,
/// bounded memory usage via temporary frame spooling, and exact-count destination finalization
/// for maximum compatibility across macOS 15+ (Apple Silicon and Intel).
public final class GifFrameEncoder: @unchecked Sendable {
    private let outputURL: URL
    private let frameDelay: Double
    private let maxWidth: Int
    private let lock = NSLock()
    private let spoolDirectory: URL

    private var spooledFrameURLs: [URL] = []
    private var recordedFrameCount: Int = 0
    private var isFinalized: Bool = false

    public var frameCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedFrameCount
    }

    public init(outputURL: URL, fps: Double = 12, maxWidth: Int = 960) {
        self.outputURL = outputURL
        let effectiveFPS = fps > 0 ? min(fps, 60.0) : 12.0
        self.frameDelay = 1.0 / effectiveFPS
        self.maxWidth = maxWidth
        self.spoolDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapCastGIF-\(UUID().uuidString)", isDirectory: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: spoolDirectory)
    }

    /// Scales (if wider than `maxWidth`) and appends a single frame to the GIF sequence.
    public func appendFrame(_ image: CGImage) throws {
        lock.lock()
        defer { lock.unlock() }

        guard !isFinalized else {
            throw GifEncoderError.alreadyFinalized
        }

        if spooledFrameURLs.isEmpty {
            try FileManager.default.createDirectory(at: spoolDirectory, withIntermediateDirectories: true)
        }

        let index = spooledFrameURLs.count
        let frameURL = spoolDirectory.appendingPathComponent(String(format: "frame_%06d.png", index))

        try autoreleasepool {
            let preparedImage = scaleImageIfNeeded(image)
            guard let destination = CGImageDestinationCreateWithURL(
                frameURL as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                throw GifEncoderError.failedToSpoolFrame
            }
            CGImageDestinationAddImage(destination, preparedImage, nil)
            guard CGImageDestinationFinalize(destination) else {
                throw GifEncoderError.failedToSpoolFrame
            }
        }

        spooledFrameURLs.append(frameURL)
        recordedFrameCount += 1
    }

    /// Writes all appended frames into the final animated GIF at `outputURL` with infinite loop count (`0`).
    public func finalize() throws -> URL {
        lock.lock()
        defer { lock.unlock() }

        guard !isFinalized else {
            throw GifEncoderError.alreadyFinalized
        }
        guard !spooledFrameURLs.isEmpty else {
            isFinalized = true
            try? FileManager.default.removeItem(at: spoolDirectory)
            throw GifEncoderError.noFramesAppended
        }

        isFinalized = true
        defer {
            try? FileManager.default.removeItem(at: spoolDirectory)
            spooledFrameURLs.removeAll()
        }

        let parentDir = outputURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        guard let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.gif.identifier as CFString,
            spooledFrameURLs.count,
            nil
        ) else {
            throw GifEncoderError.cannotCreateDestination(outputURL)
        }

        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0
            ]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: frameDelay,
                kCGImagePropertyGIFUnclampedDelayTime: frameDelay
            ]
        ]

        for frameURL in spooledFrameURLs {
            try autoreleasepool {
                guard let source = CGImageSourceCreateWithURL(frameURL as CFURL, nil),
                      let frameImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
                else {
                    throw GifEncoderError.failedToSpoolFrame
                }
                CGImageDestinationAddImage(destination, frameImage, frameProperties as CFDictionary)
            }
        }

        guard CGImageDestinationFinalize(destination) else {
            throw GifEncoderError.finalizationFailed(outputURL)
        }

        return outputURL
    }

    // MARK: - Private Scaling

    private func scaleImageIfNeeded(_ image: CGImage) -> CGImage {
        guard maxWidth > 0, image.width > maxWidth, image.width > 0, image.height > 0 else {
            return image
        }
        let targetWidth = maxWidth
        let scaleFactor = CGFloat(targetWidth) / CGFloat(image.width)
        let targetHeight = max(1, Int((CGFloat(image.height) * scaleFactor).rounded()))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: targetWidth * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }

        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return ctx.makeImage() ?? image
    }
}
