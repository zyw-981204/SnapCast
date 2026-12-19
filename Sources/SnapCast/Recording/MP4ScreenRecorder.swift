@preconcurrency import AVFoundation
import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit
import SnapCastCore

public enum ScreenRecordingError: LocalizedError, Sendable {
    case displayNotFound
    case invalidCaptureRect
    case writerCreationFailed(String)
    case writerFailed(String)
    case noFramesCaptured
    case streamFailed(String)

    public var errorDescription: String? {
        switch self {
        case .displayNotFound:
            return "未找到可录制的显示器，请检查屏幕录制权限。"
        case .invalidCaptureRect:
            return "录制区域无效，请重新选择录制范围。"
        case .writerCreationFailed(let detail):
            return "无法创建视频写入器：\(detail)"
        case .writerFailed(let detail):
            return "视频编码写入失败：\(detail)"
        case .noFramesCaptured:
            return "未捕获到有效视频帧，请确认已授予屏幕录制权限。"
        case .streamFailed(let detail):
            return "屏幕采集流异常中断：\(detail)"
        }
    }
}

public struct RecordingResult: Sendable {
    public let url: URL
    public let format: RecordingFormat
    public let duration: TimeInterval
    public let pixelSize: CGSize
    public let fileSize: Int64
}

public struct MP4RecordingConfiguration: Sendable {
    public let outputURL: URL
    public let displayID: CGDirectDisplayID
    public let screenFrame: CGRect
    public let captureGlobalRect: CGRect
    public let backingScale: CGFloat
    public let fps: Int
    public let recordSystemAudio: Bool
    public let recordMicrophone: Bool
    public let showCursor: Bool
    public let excludedWindowIDs: Set<CGWindowID>

    public init(
        outputURL: URL,
        displayID: CGDirectDisplayID,
        screenFrame: CGRect,
        captureGlobalRect: CGRect,
        backingScale: CGFloat,
        fps: Int,
        recordSystemAudio: Bool,
        recordMicrophone: Bool,
        showCursor: Bool,
        excludedWindowIDs: Set<CGWindowID>
    ) {
        self.outputURL = outputURL
        self.displayID = displayID
        self.screenFrame = screenFrame
        self.captureGlobalRect = captureGlobalRect
        self.backingScale = backingScale
        self.fps = fps
        self.recordSystemAudio = recordSystemAudio
        self.recordMicrophone = recordMicrophone
        self.showCursor = showCursor
        self.excludedWindowIDs = excludedWindowIDs
    }
}

enum ScreenCaptureFilterHelper {
    @MainActor
    static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID)
            ?? CGMainDisplayID()
    }

    static func scSourceRect(fromAppKitGlobalRect globalRect: CGRect, screenFrame: CGRect) -> CGRect {
        let localBottomLeft = CoordinateMapper.appKitRectToScreenLocal(globalRect, screenFrame: screenFrame)
        let screenBounds = CGRect(origin: .zero, size: screenFrame.size)
        let clamped = CoordinateMapper.clampRect(localBottomLeft, to: screenBounds)
        // SCStreamConfiguration.sourceRect uses display-local top-left origin in logical points.
        return CGRect(
            x: clamped.origin.x,
            y: max(0, screenFrame.height - clamped.maxY),
            width: clamped.width,
            height: clamped.height
        )
    }

    static func makeContentFilter(
        displayID: CGDirectDisplayID,
        excludingWindowIDs: Set<CGWindowID>
    ) async throws -> (display: SCDisplay, filter: SCContentFilter) {
        var lastContent: SCShareableContent?
        let maxAttempts = excludingWindowIDs.isEmpty ? 1 : 4

        for attempt in 0..<maxAttempts {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
            lastContent = content
            let matchedCount = content.windows.reduce(into: 0) { partial, window in
                if excludingWindowIDs.contains(window.windowID) {
                    partial += 1
                }
            }
            if matchedCount >= excludingWindowIDs.count || attempt == maxAttempts - 1 {
                break
            }
            try? await Task.sleep(for: .milliseconds(35))
        }

        guard let content = lastContent else {
            throw ScreenRecordingError.displayNotFound
        }
        guard let display = content.displays.first(where: { $0.displayID == displayID })
            ?? content.displays.first else {
            throw ScreenRecordingError.displayNotFound
        }

        let excludedWindows = content.windows.filter { excludingWindowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
        return (display, filter)
    }
}

public final class MP4ScreenRecorder: @unchecked Sendable {
    private let config: MP4RecordingConfiguration
    private let writerQueue = DispatchQueue(
        label: "uno.zywcly.snapcast.mp4-writer",
        qos: .userInitiated
    )

    private var stream: SCStream?
    private var outputProxy: StreamOutputProxy?

    // All properties below are accessed exclusively on `writerQueue`.
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var systemAudioInput: AVAssetWriterInput?
    private var micAudioInput: AVAssetWriterInput?
    private var timeline = PauseTimeline()
    private var sessionStarted = false
    private var isStopping = false
    private var videoFrameCount = 0
    private var lastVideoPTS: CMTime?
    private var lastSystemAudioPTS: CMTime?
    private var lastMicAudioPTS: CMTime?
    private var lastRawHostTime: CMTime?
    private var pixelDimensions: (width: Int, height: Int) = (2, 2)
    private var captureError: Error?

    public var onStreamError: (@Sendable (Error) -> Void)?

    public init(configuration: MP4RecordingConfiguration) {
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

        let dims = CoordinateMapper.evenDimensions(for: sourceRect.size, scale: config.backingScale)
        let targetFPS = max(1, min(60, config.fps))
        let (_, filter) = try await ScreenCaptureFilterHelper.makeContentFilter(
            displayID: config.displayID,
            excludingWindowIDs: config.excludedWindowIDs
        )

        let micAllowed = config.recordMicrophone
            && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            && AVCaptureDevice.default(for: .audio) != nil

        let streamConfig = SCStreamConfiguration()
        streamConfig.sourceRect = sourceRect
        streamConfig.width = dims.width
        streamConfig.height = dims.height
        streamConfig.scalesToFit = true
        streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(targetFPS))
        streamConfig.pixelFormat = kCVPixelFormatType_32BGRA
        streamConfig.queueDepth = 6
        streamConfig.showsCursor = config.showCursor
        streamConfig.capturesAudio = config.recordSystemAudio
        streamConfig.sampleRate = 48_000
        streamConfig.channelCount = 2
        streamConfig.excludesCurrentProcessAudio = true
        streamConfig.captureMicrophone = micAllowed

        try prepareAssetWriter(
            dimensions: dims,
            fps: targetFPS,
            enableSystemAudio: config.recordSystemAudio,
            enableMicrophone: micAllowed
        )

        let proxy = StreamOutputProxy(
            onSample: { [weak self] sampleBuffer, type in
                self?.handleSampleBufferOnWriterQueue(sampleBuffer, of: type)
            },
            onStopWithError: { [weak self] error in
                self?.handleStreamError(error)
            }
        )

        let stream = SCStream(filter: filter, configuration: streamConfig, delegate: proxy)
        try stream.addStreamOutput(proxy, type: .screen, sampleHandlerQueue: writerQueue)
        if config.recordSystemAudio {
            try stream.addStreamOutput(proxy, type: .audio, sampleHandlerQueue: writerQueue)
        }
        if micAllowed {
            try stream.addStreamOutput(proxy, type: .microphone, sampleHandlerQueue: writerQueue)
        }

        self.outputProxy = proxy
        self.stream = stream

        do {
            try await stream.startCapture()
        } catch {
            cleanupFailedStart()
            throw ScreenRecordingError.streamFailed(error.localizedDescription)
        }
    }

    public func pause() {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        writerQueue.sync {
            guard !isStopping else { return }
            let pauseTime = lastRawHostTime.map { CMTimeMaximum(now, $0) } ?? now
            timeline.pause(at: pauseTime)
        }
    }

    public func resume() {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        writerQueue.sync {
            guard !isStopping else { return }
            let resumeTime = lastRawHostTime.map { CMTimeMaximum(now, $0) } ?? now
            timeline.resume(at: resumeTime)
        }
    }

    public var isPaused: Bool {
        writerQueue.sync { timeline.isPaused }
    }

    public func currentElapsedSeconds() -> TimeInterval {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        return writerQueue.sync {
            guard sessionStarted else { return 0 }
            let ref = lastRawHostTime.map { CMTimeMaximum(now, $0) } ?? now
            return max(0, timeline.elapsedSeconds(at: ref))
        }
    }

    public func stop() async throws -> RecordingResult {
        if let activeStream = stream {
            do {
                try await activeStream.stopCapture()
            } catch {
                // Ignore already-stopped stream errors when tearing down.
            }
        }
        self.stream = nil
        self.outputProxy = nil

        let snapshot: (
            writer: AVAssetWriter?,
            started: Bool,
            frames: Int,
            duration: TimeInterval,
            dims: (width: Int, height: Int),
            error: Error?
        ) = writerQueue.sync {
            isStopping = true
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            let ref = lastRawHostTime.map { CMTimeMaximum(now, $0) } ?? now
            let elapsed = sessionStarted ? max(0, timeline.elapsedSeconds(at: ref)) : 0
            let fallbackDuration = lastVideoPTS.map { max(0, CMTimeGetSeconds($0)) } ?? 0
            let finalDuration = max(elapsed, fallbackDuration)

            if sessionStarted, let writer = assetWriter, writer.status == .writing {
                // Unconditionally mark all added inputs finished so AVAssetWriter never hangs
                // even when an optional system audio or microphone track produced zero samples.
                videoInput?.markAsFinished()
                systemAudioInput?.markAsFinished()
                micAudioInput?.markAsFinished()
            }

            return (assetWriter, sessionStarted, videoFrameCount, finalDuration, pixelDimensions, captureError)
        }

        guard let writer = snapshot.writer else {
            throw ScreenRecordingError.writerFailed("写入器未初始化")
        }

        guard snapshot.started, snapshot.frames > 0 else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: config.outputURL)
            if let captureError = snapshot.error {
                throw ScreenRecordingError.streamFailed(captureError.localizedDescription)
            }
            throw ScreenRecordingError.noFramesCaptured
        }

        if writer.status == .writing {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                writer.finishWriting {
                    continuation.resume()
                }
            }
        }

        writerQueue.sync {
            assetWriter = nil
            videoInput = nil
            pixelBufferAdaptor = nil
            systemAudioInput = nil
            micAudioInput = nil
        }

        if writer.status == .failed {
            let reason = writer.error?.localizedDescription ?? "未知写入错误"
            throw ScreenRecordingError.writerFailed(reason)
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: config.outputURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        return RecordingResult(
            url: config.outputURL,
            format: .mp4,
            duration: snapshot.duration,
            pixelSize: CGSize(width: snapshot.dims.width, height: snapshot.dims.height),
            fileSize: fileSize
        )
    }

    public func discard() async {
        if let activeStream = stream {
            try? await activeStream.stopCapture()
        }
        self.stream = nil
        self.outputProxy = nil

        let writer: AVAssetWriter? = writerQueue.sync {
            isStopping = true
            let w = assetWriter
            assetWriter = nil
            videoInput = nil
            pixelBufferAdaptor = nil
            systemAudioInput = nil
            micAudioInput = nil
            return w
        }
        writer?.cancelWriting()
        try? FileManager.default.removeItem(at: config.outputURL)
    }

    // MARK: - Private Setup & Sample Handling

    private func prepareAssetWriter(
        dimensions: (width: Int, height: Int),
        fps: Int,
        enableSystemAudio: Bool,
        enableMicrophone: Bool
    ) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: config.outputURL.path) {
            try? fm.removeItem(at: config.outputURL)
        }

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: config.outputURL, fileType: .mp4)
        } catch {
            throw ScreenRecordingError.writerCreationFailed(error.localizedDescription)
        }
        writer.shouldOptimizeForNetworkUse = true

        let estimatedBitrate = max(2_500_000, dimensions.width * dimensions.height * (fps >= 50 ? 6 : 4))
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: dimensions.width,
            AVVideoHeightKey: dimensions.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: min(estimatedBitrate, 25_000_000),
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: max(fps, fps * 2),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoAllowFrameReorderingKey: false
            ]
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true

        let pixelAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: dimensions.width,
            kCVPixelBufferHeightKey as String: dimensions.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: pixelAttributes
        )

        guard writer.canAdd(vInput) else {
            throw ScreenRecordingError.writerCreationFailed("无法添加 H.264 视频轨道")
        }
        writer.add(vInput)

        var sysInput: AVAssetWriterInput?
        if enableSystemAudio {
            let sysSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: sysSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                sysInput = input
            }
        }

        var micInput: AVAssetWriterInput?
        if enableMicrophone {
            let micSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 96_000
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: micSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                micInput = input
            }
        }

        guard writer.startWriting() else {
            let detail = writer.error?.localizedDescription ?? "startWriting 返回 false"
            throw ScreenRecordingError.writerCreationFailed(detail)
        }

        writerQueue.sync {
            self.assetWriter = writer
            self.videoInput = vInput
            self.pixelBufferAdaptor = adaptor
            self.systemAudioInput = sysInput
            self.micAudioInput = micInput
            self.timeline.reset()
            self.sessionStarted = false
            self.isStopping = false
            self.videoFrameCount = 0
            self.lastVideoPTS = nil
            self.lastSystemAudioPTS = nil
            self.lastMicAudioPTS = nil
            self.lastRawHostTime = nil
            self.pixelDimensions = dimensions
            self.captureError = nil
        }
    }

    private func cleanupFailedStart() {
        let writer: AVAssetWriter? = writerQueue.sync {
            isStopping = true
            let w = assetWriter
            assetWriter = nil
            videoInput = nil
            pixelBufferAdaptor = nil
            systemAudioInput = nil
            micAudioInput = nil
            return w
        }
        writer?.cancelWriting()
        try? FileManager.default.removeItem(at: config.outputURL)
        stream = nil
        outputProxy = nil
    }

    private func handleStreamError(_ error: Error) {
        writerQueue.async { [weak self] in
            guard let self, !self.isStopping else { return }
            self.captureError = error
            self.onStreamError?(error)
        }
    }

    private func handleSampleBufferOnWriterQueue(
        _ sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard !isStopping,
              CMSampleBufferIsValid(sampleBuffer),
              CMSampleBufferDataIsReady(sampleBuffer),
              let writer = assetWriter,
              writer.status == .writing else {
            return
        }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPTS.isValid, !rawPTS.isIndefinite else { return }

        if let prevRaw = lastRawHostTime {
            lastRawHostTime = CMTimeMaximum(prevRaw, rawPTS)
        } else {
            lastRawHostTime = rawPTS
        }

        switch type {
        case .screen:
            handleVideoSample(sampleBuffer, rawPTS: rawPTS, writer: writer)
        case .audio:
            handleAudioSample(
                sampleBuffer,
                rawPTS: rawPTS,
                input: systemAudioInput,
                lastPTS: &lastSystemAudioPTS
            )
        case .microphone:
            handleAudioSample(
                sampleBuffer,
                rawPTS: rawPTS,
                input: micAudioInput,
                lastPTS: &lastMicAudioPTS
            )
        @unknown default:
            break
        }
    }

    private func handleVideoSample(
        _ sampleBuffer: CMSampleBuffer,
        rawPTS: CMTime,
        writer: AVAssetWriter
    ) {
        guard isCompleteVideoFrame(sampleBuffer),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let videoInput,
              let adaptor = pixelBufferAdaptor else {
            return
        }

        guard let adjustedPTS = timeline.adjust(sampleTime: rawPTS),
              adjustedPTS.isValid,
              CMTimeCompare(adjustedPTS, .zero) >= 0 else {
            return
        }

        if let lastPTS = lastVideoPTS, CMTimeCompare(adjustedPTS, lastPTS) <= 0 {
            return
        }

        if !sessionStarted {
            writer.startSession(atSourceTime: adjustedPTS)
            sessionStarted = true
        }

        guard videoInput.isReadyForMoreMediaData else { return }

        if adaptor.append(pixelBuffer, withPresentationTime: adjustedPTS) {
            lastVideoPTS = adjustedPTS
            videoFrameCount += 1
        }
    }

    private func handleAudioSample(
        _ sampleBuffer: CMSampleBuffer,
        rawPTS: CMTime,
        input: AVAssetWriterInput?,
        lastPTS: inout CMTime?
    ) {
        // Wait until first video frame opens the AVAssetWriter session so audio never precedes video start.
        guard sessionStarted, let input, input.isReadyForMoreMediaData else {
            return
        }

        guard let adjustedPTS = timeline.adjust(sampleTime: rawPTS),
              adjustedPTS.isValid,
              CMTimeCompare(adjustedPTS, .zero) >= 0 else {
            return
        }

        if let prev = lastPTS, CMTimeCompare(adjustedPTS, prev) <= 0 {
            return
        }

        guard let retimed = Self.retimeSampleBuffer(sampleBuffer, to: adjustedPTS) else {
            return
        }

        if input.append(retimed) {
            lastPTS = adjustedPTS
        }
    }

    private func isCompleteVideoFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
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

    private static func retimeSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        to newPTS: CMTime
    ) -> CMSampleBuffer? {
        let originalPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let offset = CMTimeSubtract(newPTS, originalPTS)

        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer,
            entryCount: 0,
            arrayToFill: nil,
            entriesNeededOut: &count
        ) == noErr, count > 0 else {
            return nil
        }

        var timingInfos = Array(repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(
            sampleBuffer,
            entryCount: count,
            arrayToFill: &timingInfos,
            entriesNeededOut: &count
        ) == noErr else {
            return nil
        }

        for index in timingInfos.indices {
            if timingInfos[index].presentationTimeStamp.isValid {
                timingInfos[index].presentationTimeStamp = CMTimeAdd(
                    timingInfos[index].presentationTimeStamp,
                    offset
                )
            }
            if timingInfos[index].decodeTimeStamp.isValid {
                timingInfos[index].decodeTimeStamp = CMTimeAdd(
                    timingInfos[index].decodeTimeStamp,
                    offset
                )
            }
        }

        var retimed: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timingInfos,
            sampleBufferOut: &retimed
        )
        return status == noErr ? retimed : nil
    }
}

final class StreamOutputProxy: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let onSample: (CMSampleBuffer, SCStreamOutputType) -> Void
    private let onStopWithError: (Error) -> Void

    init(
        onSample: @escaping (CMSampleBuffer, SCStreamOutputType) -> Void,
        onStopWithError: @escaping (Error) -> Void
    ) {
        self.onSample = onSample
        self.onStopWithError = onStopWithError
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        onSample(sampleBuffer, type)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStopWithError(error)
    }
}
