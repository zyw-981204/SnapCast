import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit
import SnapCastCore

public struct GifRecordingConfiguration: Sendable {
    public let outputURL: URL
    public let displayID: CGDirectDisplayID
    public let screenFrame: CGRect
    public let captureGlobalRect: CGRect
    public let backingScale: CGFloat
    public let fps: Double
    public let maxWidth: Int
    public let showCursor: Bool
    public let excludedWindowIDs: Set<CGWindowID>

    public init(
        outputURL: URL,
        displayID: CGDirectDisplayID,
        screenFrame: CGRect,
        captureGlobalRect: CGRect,
        backingScale: CGFloat,
        fps: Double = 12,
        maxWidth: Int = 960,
        showCursor: Bool = true,
        excludedWindowIDs: Set<CGWindowID>
    ) {
        self.outputURL = outputURL
        self.displayID = displayID
        self.screenFrame = screenFrame
        self.captureGlobalRect = captureGlobalRect
        self.backingScale = backingScale
        self.fps = fps
        self.maxWidth = maxWidth
        self.showCursor = showCursor
        self.excludedWindowIDs = excludedWindowIDs
    }
}

public final class GifScreenRecorder: @unchecked Sendable {
    private let config: GifRecordingConfiguration
    private let encodeQueue = DispatchQueue(
        label: "uno.zywcly.snapcast.gif-encoder",
        qos: .userInitiated
    )
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private var stream: SCStream?
    private var outputProxy: StreamOutputProxy?

    // Accessed exclusively on `encodeQueue`.
    private var encoder: GifFrameEncoder?
    private var timeline = PauseTimeline()
    private var isStopping = false
    private var sessionStarted = false
    private var lastAcceptedAdjustedPTS: CMTime?
    private var lastRawHostTime: CMTime?
    private var outputPixelSize: CGSize = .zero
    private var captureError: Error?

    public var onStreamError: (@Sendable (Error) -> Void)?

    public init(configuration: GifRecordingConfiguration) {
        self.config = configuration
    }

    public func start() async throws {
        let sourceRect = ScreenCaptureFilterHelper.scSourceRect(
            fromAppKitGlobalRect: config.captureGlobalRect,
            screenFrame: config.screenFrame
        )
        guard sourceRect.width >= 2, sourceRect.height >= 2 else {
            throw ScreenRecordingError.invalidCaptureRect
        }

        let targetFPS = max(1.0, min(30.0, config.fps))
        let maxWidth = max(64, config.maxWidth)

        // Compute capture dimensions capped to maxWidth while preserving aspect ratio and even values.
        let rawDims = CoordinateMapper.evenDimensions(for: sourceRect.size, scale: config.backingScale)
        let captureDims: (width: Int, height: Int)
        if rawDims.width > maxWidth {
            let ratio = Double(maxWidth) / Double(rawDims.width)
            let scaledHeight = max(2, Int((Double(rawDims.height) * ratio).rounded()))
            let evenWidth = max(2, maxWidth - (maxWidth % 2))
            let evenHeight = max(2, scaledHeight - (scaledHeight % 2))
            captureDims = (evenWidth, evenHeight)
        } else {
            captureDims = rawDims
        }

        let (_, filter) = try await ScreenCaptureFilterHelper.makeContentFilter(
            displayID: config.displayID,
            excludingWindowIDs: config.excludedWindowIDs
        )

        let streamConfig = SCStreamConfiguration()
        streamConfig.sourceRect = sourceRect
        streamConfig.width = captureDims.width
        streamConfig.height = captureDims.height
        streamConfig.scalesToFit = true
        streamConfig.minimumFrameInterval = CMTime(
            value: 1,
            timescale: CMTimeScale(max(1, Int(targetFPS.rounded())))
        )
        streamConfig.pixelFormat = kCVPixelFormatType_32BGRA
        streamConfig.queueDepth = 4
        streamConfig.showsCursor = config.showCursor
        streamConfig.capturesAudio = false

        let gifEncoder = GifFrameEncoder(
            outputURL: config.outputURL,
            fps: targetFPS,
            maxWidth: maxWidth
        )

        encodeQueue.sync {
            self.encoder = gifEncoder
            self.timeline.reset()
            self.isStopping = false
            self.sessionStarted = false
            self.lastAcceptedAdjustedPTS = nil
            self.lastRawHostTime = nil
            self.outputPixelSize = CGSize(width: captureDims.width, height: captureDims.height)
            self.captureError = nil
        }

        let proxy = StreamOutputProxy(
            onSample: { [weak self] sampleBuffer, type in
                guard type == .screen else { return }
                self?.handleVideoSampleOnQueue(sampleBuffer, minFrameInterval: 1.0 / targetFPS)
            },
            onStopWithError: { [weak self] error in
                self?.encodeQueue.async { [weak self] in
                    guard let self, !self.isStopping else { return }
                    self.captureError = error
                    self.onStreamError?(error)
                }
            }
        )

        let stream = SCStream(filter: filter, configuration: streamConfig, delegate: proxy)
        try stream.addStreamOutput(proxy, type: .screen, sampleHandlerQueue: encodeQueue)

        self.outputProxy = proxy
        self.stream = stream

        do {
            try await stream.startCapture()
        } catch {
            encodeQueue.sync {
                self.isStopping = true
                self.encoder = nil
            }
            self.stream = nil
            self.outputProxy = nil
            try? FileManager.default.removeItem(at: config.outputURL)
            throw ScreenRecordingError.streamFailed(error.localizedDescription)
        }
    }

    public func pause() {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        encodeQueue.sync {
            guard !isStopping else { return }
            let pauseTime = lastRawHostTime.map { CMTimeMaximum(now, $0) } ?? now
            timeline.pause(at: pauseTime)
        }
    }

    public func resume() {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        encodeQueue.sync {
            guard !isStopping else { return }
            let resumeTime = lastRawHostTime.map { CMTimeMaximum(now, $0) } ?? now
            timeline.resume(at: resumeTime)
        }
    }

    public var isPaused: Bool {
        encodeQueue.sync { timeline.isPaused }
    }

    public func currentElapsedSeconds() -> TimeInterval {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        return encodeQueue.sync {
            guard sessionStarted else { return 0 }
            let ref = lastRawHostTime.map { CMTimeMaximum(now, $0) } ?? now
            return max(0, timeline.elapsedSeconds(at: ref))
        }
    }

    public func stop() async throws -> RecordingResult {
        if let activeStream = stream {
            try? await activeStream.stopCapture()
        }
        self.stream = nil
        self.outputProxy = nil

        return try encodeQueue.sync {
            isStopping = true
            guard let activeEncoder = encoder else {
                throw ScreenRecordingError.writerFailed("GIF 编码器未初始化")
            }
            defer { self.encoder = nil }

            guard activeEncoder.frameCount > 0 else {
                try? FileManager.default.removeItem(at: config.outputURL)
                if let err = captureError {
                    throw ScreenRecordingError.streamFailed(err.localizedDescription)
                }
                throw ScreenRecordingError.noFramesCaptured
            }

            let finalizedURL = try activeEncoder.finalize()
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            let ref = lastRawHostTime.map { CMTimeMaximum(now, $0) } ?? now
            let timelineElapsed = sessionStarted ? max(0, timeline.elapsedSeconds(at: ref)) : 0
            let frameBasedDuration = Double(activeEncoder.frameCount) / max(1.0, config.fps)
            let duration = max(timelineElapsed, frameBasedDuration)

            let attrs = try? FileManager.default.attributesOfItem(atPath: finalizedURL.path)
            let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

            return RecordingResult(
                url: finalizedURL,
                format: .gif,
                duration: duration,
                pixelSize: outputPixelSize,
                fileSize: fileSize
            )
        }
    }

    public func discard() async {
        if let activeStream = stream {
            try? await activeStream.stopCapture()
        }
        self.stream = nil
        self.outputProxy = nil

        encodeQueue.sync {
            isStopping = true
            encoder = nil
        }
        try? FileManager.default.removeItem(at: config.outputURL)
    }

    private func handleVideoSampleOnQueue(_ sampleBuffer: CMSampleBuffer, minFrameInterval: Double) {
        guard !isStopping,
              let encoder,
              CMSampleBufferIsValid(sampleBuffer),
              CMSampleBufferDataIsReady(sampleBuffer),
              isCompleteFrame(sampleBuffer),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPTS.isValid, !rawPTS.isIndefinite else { return }

        if let prevRaw = lastRawHostTime {
            lastRawHostTime = CMTimeMaximum(prevRaw, rawPTS)
        } else {
            lastRawHostTime = rawPTS
        }

        guard let adjustedPTS = timeline.adjust(sampleTime: rawPTS),
              adjustedPTS.isValid,
              CMTimeCompare(adjustedPTS, .zero) >= 0 else {
            return
        }

        // Throttle frames slightly under target interval so GIF timing stays accurate.
        if let prevPTS = lastAcceptedAdjustedPTS {
            let delta = CMTimeGetSeconds(CMTimeSubtract(adjustedPTS, prevPTS))
            if delta < minFrameInterval * 0.85 {
                return
            }
        }

        let ciImage = CIImage(cvImageBuffer: pixelBuffer)
        let extent = CGRect(
            x: 0,
            y: 0,
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer)
        )
        guard let cgImage = ciContext.createCGImage(ciImage, from: extent) else {
            return
        }

        do {
            try encoder.appendFrame(cgImage)
            sessionStarted = true
            lastAcceptedAdjustedPTS = adjustedPTS
            outputPixelSize = CGSize(width: cgImage.width, height: cgImage.height)
        } catch {
            captureError = error
        }
    }

    private func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: false
        ) as? [[SCStreamFrameInfo: Any]],
              let first = attachments.first,
              let rawStatus = first[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus) else {
            return false
        }
        return status == .complete
    }
}
