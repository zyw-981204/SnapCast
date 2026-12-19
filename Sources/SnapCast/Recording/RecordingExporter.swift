@preconcurrency import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import SnapCastCore

public enum RecordingExportError: LocalizedError, Sendable {
    case invalidTimeRange
    case noVideoTrack
    case exportSessionCreationFailed
    case exportFailed(String)
    case gifLoadFailed
    case noFramesGenerated

    public var errorDescription: String? {
        switch self {
        case .invalidTimeRange:
            return "裁剪区间过短（至少需要 0.2 秒）。"
        case .noVideoTrack:
            return "未在录制文件中找到有效视频轨道。"
        case .exportSessionCreationFailed:
            return "无法创建无损导出会话。"
        case .exportFailed(let detail):
            return "视频导出失败：\(detail)"
        case .gifLoadFailed:
            return "无法读取原始 GIF 帧数据。"
        case .noFramesGenerated:
            return "未能从所选区间提取有效画面帧。"
        }
    }
}

/// Off-MainActor native macOS recording trim, `<10MB` H.264 re-encoder, and MP4→GIF converter.
/// Zero third-party dependencies; runs identically on Apple Silicon (`arm64`) and Intel (`x86_64`).
public enum RecordingExporter {

    // MARK: - 1. Lossless MP4 Trim (AVAssetExportPresetPassthrough, <150ms)

    public static func trimMP4Lossless(
        sourceURL: URL,
        startTime: Double,
        endTime: Double,
        outputURL: URL
    ) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        let loadedDuration = try await asset.load(.duration)
        let totalSeconds = max(0, CMTimeGetSeconds(loadedDuration))
        let clampedStart = max(0, min(startTime, totalSeconds))
        let clampedEnd = max(clampedStart, min(endTime, totalSeconds))
        let clipDuration = clampedEnd - clampedStart
        guard clipDuration >= 0.2 else {
            throw RecordingExportError.invalidTimeRange
        }

        guard let exportSession = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetPassthrough
        ) else {
            throw RecordingExportError.exportSessionCreationFailed
        }

        exportSession.timeRange = CMTimeRange(
            start: CMTime(seconds: clampedStart, preferredTimescale: 600),
            duration: CMTime(seconds: clipDuration, preferredTimescale: 600)
        )
        exportSession.shouldOptimizeForNetworkUse = true

        let (stagingURL, needsAtomicReplace) = try prepareStagingURL(
            sourceURL: sourceURL,
            destinationURL: outputURL
        )
        do {
            try await exportSession.export(to: stagingURL, as: .mp4)
            return try finalizeOutput(
                stagingURL: stagingURL,
                destinationURL: outputURL,
                needsAtomicReplace: needsAtomicReplace
            )
        } catch {
            try? FileManager.default.removeItem(at: stagingURL)
            throw RecordingExportError.exportFailed(error.localizedDescription)
        }
    }

    // MARK: - 2. Native ImageIO GIF Trim

    public static func trimGIF(
        sourceURL: URL,
        startFraction: Double,
        endFraction: Double,
        outputURL: URL
    ) async throws -> URL {
        let safeStart = max(0.0, min(1.0, startFraction))
        let safeEnd = max(safeStart, min(1.0, endFraction))
        guard safeEnd - safeStart > 0.01 else {
            throw RecordingExportError.invalidTimeRange
        }

        return try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
                throw RecordingExportError.gifLoadFailed
            }
            let totalFrames = CGImageSourceGetCount(source)
            guard totalFrames > 0 else {
                throw RecordingExportError.gifLoadFailed
            }

            let startIndex = max(0, min(totalFrames - 1, Int((safeStart * Double(totalFrames)).rounded(.down))))
            let endIndex = max(startIndex + 1, min(totalFrames, Int((safeEnd * Double(totalFrames)).rounded(.up))))

            let fps = estimateGIFFPS(source: source, sampleCount: min(totalFrames, 12))
            let firstFrame = CGImageSourceCreateImageAtIndex(source, startIndex, nil)
            let maxWidth = max(64, firstFrame?.width ?? 960)

            let (stagingURL, needsAtomicReplace) = try prepareStagingURL(
                sourceURL: sourceURL,
                destinationURL: outputURL
            )

            do {
                let encoder = GifFrameEncoder(outputURL: stagingURL, fps: fps, maxWidth: maxWidth)
                var appended = 0
                for idx in startIndex..<endIndex {
                    try Task.checkCancellation()
                    if let cgImage = CGImageSourceCreateImageAtIndex(source, idx, nil) {
                        try encoder.appendFrame(cgImage)
                        appended += 1
                    }
                }
                guard appended > 0 else {
                    throw RecordingExportError.noFramesGenerated
                }
                _ = try encoder.finalize()
                return try finalizeOutput(
                    stagingURL: stagingURL,
                    destinationURL: outputURL,
                    needsAtomicReplace: needsAtomicReplace
                )
            } catch {
                try? FileManager.default.removeItem(at: stagingURL)
                throw error
            }
        }.value
    }

    // MARK: - 3. Compressed <10MB MP4 Export (VideoToolbox H.264 + Mixed AAC)

    public static func exportCompressedMP4(
        sourceURL: URL,
        startTime: Double? = nil,
        endTime: Double? = nil,
        targetMaxMB: Double = 9.5,
        outputURL: URL
    ) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        let loadedDuration = try await asset.load(.duration)
        let totalSeconds = max(0, CMTimeGetSeconds(loadedDuration))
        let trimStart = max(0, min(startTime ?? 0, totalSeconds))
        let trimEnd = max(trimStart, min(endTime ?? totalSeconds, totalSeconds))
        let clipDuration = trimEnd - trimStart
        guard clipDuration >= 0.2 else {
            throw RecordingExportError.invalidTimeRange
        }

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw RecordingExportError.noVideoTrack
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let nominalFPS = Double(try await videoTrack.load(.nominalFrameRate))
        let estimatedDataRate = Double(try await videoTrack.load(.estimatedDataRate))
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []

        let safeFPS = (nominalFPS > 1 && nominalFPS <= 120) ? nominalFPS : 30.0
        // Leave 6% container/mux overhead headroom so output stays safely below targetMaxMB.
        let targetBytes = max(0.5, targetMaxMB) * 1_024.0 * 1_024.0 * 0.94
        let totalBitsPerSecond = (targetBytes * 8.0) / clipDuration
        let hasAudio = !audioTracks.isEmpty
        let audioBitrate: Double = hasAudio ? max(48_000, min(96_000, totalBitsPerSecond * 0.16)) : 0
        let budgetVideoBitrate = totalBitsPerSecond - audioBitrate
        let cappedByOriginal = estimatedDataRate > 100_000
            ? min(estimatedDataRate, budgetVideoBitrate)
            : budgetVideoBitrate
        let videoBitrate = Int(max(280_000, min(8_000_000, cappedByOriginal)))

        // Downscale oversized Retina dimensions cleanly when target bitrate is tight.
        let maxLongSide: CGFloat = videoBitrate < 1_400_000 ? 1280 : 1920
        let outputSize = scaledEvenSize(from: naturalSize, maxLongSide: maxLongSide)

        let (stagingURL, needsAtomicReplace) = try prepareStagingURL(
            sourceURL: sourceURL,
            destinationURL: outputURL
        )

        let timeRange = CMTimeRange(
            start: CMTime(seconds: trimStart, preferredTimescale: 600),
            duration: CMTime(seconds: clipDuration, preferredTimescale: 600)
        )

        do {
            try await transcodeAsset(
                asset: asset,
                videoTrack: videoTrack,
                audioTracks: audioTracks,
                timeRange: timeRange,
                outputURL: stagingURL,
                outputSize: outputSize,
                preferredTransform: preferredTransform,
                fps: safeFPS,
                videoBitrate: videoBitrate,
                audioBitrate: Int(audioBitrate)
            )
            return try finalizeOutput(
                stagingURL: stagingURL,
                destinationURL: outputURL,
                needsAtomicReplace: needsAtomicReplace
            )
        } catch {
            try? FileManager.default.removeItem(at: stagingURL)
            throw error
        }
    }

    // MARK: - 4. MP4 -> High-Quality GIF Conversion

    public static func convertMP4ToGIF(
        sourceURL: URL,
        startTime: Double? = nil,
        endTime: Double? = nil,
        fps: Double = 12,
        maxWidth: Int = 800,
        outputURL: URL
    ) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        let loadedDuration = try await asset.load(.duration)
        let totalSeconds = max(0, CMTimeGetSeconds(loadedDuration))
        let trimStart = max(0, min(startTime ?? 0, totalSeconds))
        let trimEnd = max(trimStart, min(endTime ?? totalSeconds, totalSeconds))
        let clipDuration = trimEnd - trimStart
        guard clipDuration >= 0.2 else {
            throw RecordingExportError.invalidTimeRange
        }

        let desiredFPS = max(4.0, min(20.0, fps))
        let maxFrameCount = 360
        let rawFrameCount = max(2, Int((clipDuration * desiredFPS).rounded()))
        let frameCount = min(rawFrameCount, maxFrameCount)
        let effectiveFPS = max(2.0, Double(frameCount) / clipDuration)
        let safeMaxWidth = max(120, min(1280, maxWidth))

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: CGFloat(safeMaxWidth), height: CGFloat(safeMaxWidth) * 2.0)
        let tolerance = CMTime(seconds: 0.04, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let (stagingURL, needsAtomicReplace) = try prepareStagingURL(
            sourceURL: sourceURL,
            destinationURL: outputURL
        )

        do {
            let encoder = GifFrameEncoder(
                outputURL: stagingURL,
                fps: effectiveFPS,
                maxWidth: safeMaxWidth
            )
            var appended = 0
            for idx in 0..<frameCount {
                try Task.checkCancellation()
                let progress = frameCount > 1 ? Double(idx) / Double(frameCount - 1) : 0.0
                let sampleTime = CMTime(
                    seconds: trimStart + progress * clipDuration,
                    preferredTimescale: 600
                )
                if let result = try? await generator.image(at: sampleTime) {
                    try encoder.appendFrame(result.image)
                    appended += 1
                }
            }

            guard appended > 0 else {
                throw RecordingExportError.noFramesGenerated
            }
            _ = try encoder.finalize()
            return try finalizeOutput(
                stagingURL: stagingURL,
                destinationURL: outputURL,
                needsAtomicReplace: needsAtomicReplace
            )
        } catch {
            try? FileManager.default.removeItem(at: stagingURL)
            throw error
        }
    }

    // MARK: - Private Transcode & File Helpers

    private static func transcodeAsset(
        asset: AVURLAsset,
        videoTrack: AVAssetTrack,
        audioTracks: [AVAssetTrack],
        timeRange: CMTimeRange,
        outputURL: URL,
        outputSize: CGSize,
        preferredTransform: CGAffineTransform,
        fps: Double,
        videoBitrate: Int,
        audioBitrate: Int
    ) async throws {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = timeRange

        let videoReaderSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let videoOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: videoReaderSettings
        )
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else {
            throw RecordingExportError.exportFailed("无法添加视频解码输出。")
        }
        reader.add(videoOutput)

        var audioOutput: AVAssetReaderAudioMixOutput?
        if !audioTracks.isEmpty && audioBitrate > 0 {
            let pcmSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let mixOut = AVAssetReaderAudioMixOutput(
                audioTracks: audioTracks,
                audioSettings: pcmSettings
            )
            mixOut.alwaysCopiesSampleData = false
            if reader.canAdd(mixOut) {
                reader.add(mixOut)
                audioOutput = mixOut
            }
        }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        let videoWriterSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(outputSize.width),
            AVVideoHeightKey: Int(outputSize.height),
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: videoBitrate,
                AVVideoMaxKeyFrameIntervalKey: Int(max(15, (fps * 2.0).rounded())),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoWriterSettings)
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = preferredTransform
        guard writer.canAdd(videoInput) else {
            throw RecordingExportError.exportFailed("无法添加 H.264 视频编码输入。")
        }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if audioOutput != nil {
            let aacSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: audioBitrate
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            } else {
                audioOutput = nil
            }
        }

        guard reader.startReading() else {
            throw RecordingExportError.exportFailed(
                reader.error?.localizedDescription ?? "无法启动媒体读取器。"
            )
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw RecordingExportError.exportFailed(
                writer.error?.localizedDescription ?? "无法启动 MP4 写入器。"
            )
        }
        writer.startSession(atSourceTime: timeRange.start)

        // Pump video and audio on dedicated queues with strict at-most-once per-track completion
        // and immediate fail-fast cancellation encapsulated in an `@unchecked Sendable` coordinator.
        final class TranscodePump: @unchecked Sendable {
            private enum TrackKind {
                case video
                case audio
            }

            let reader: AVAssetReader
            let writer: AVAssetWriter
            let videoOutput: AVAssetReaderTrackOutput
            let videoInput: AVAssetWriterInput
            let audioOutput: AVAssetReaderAudioMixOutput?
            let audioInput: AVAssetWriterInput?

            private let lock = NSLock()
            private var videoCompleted = false
            private var audioCompleted: Bool
            private var finished = false
            private var continuation: CheckedContinuation<Void, Error>?

            init(
                reader: AVAssetReader,
                writer: AVAssetWriter,
                videoOutput: AVAssetReaderTrackOutput,
                videoInput: AVAssetWriterInput,
                audioOutput: AVAssetReaderAudioMixOutput?,
                audioInput: AVAssetWriterInput?
            ) {
                self.reader = reader
                self.writer = writer
                self.videoOutput = videoOutput
                self.videoInput = videoInput
                self.audioOutput = audioOutput
                self.audioInput = audioInput
                self.audioCompleted = (audioOutput == nil || audioInput == nil)
            }

            func run() async throws {
                let videoQueue = DispatchQueue(label: "uno.zywcly.snapcast.export.video", qos: .userInitiated)
                let audioQueue = DispatchQueue(label: "uno.zywcly.snapcast.export.audio", qos: .userInitiated)

                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    self.lock.lock()
                    self.continuation = cont
                    self.lock.unlock()

                    self.videoInput.requestMediaDataWhenReady(on: videoQueue) { [weak self] in
                        self?.pumpVideo()
                    }
                    if let aInput = self.audioInput {
                        aInput.requestMediaDataWhenReady(on: audioQueue) { [weak self] in
                            self?.pumpAudio()
                        }
                    }
                }
            }

            private func isTrackActive(_ kind: TrackKind) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if finished { return false }
                switch kind {
                case .video: return !videoCompleted
                case .audio: return !audioCompleted
                }
            }

            private func pumpVideo() {
                while isTrackActive(.video), videoInput.isReadyForMoreMediaData {
                    if reader.status != .reading {
                        videoInput.markAsFinished()
                        completeTrack(.video, error: nil)
                        return
                    }
                    if let sample = videoOutput.copyNextSampleBuffer() {
                        if !videoInput.append(sample) {
                            videoInput.markAsFinished()
                            completeTrack(
                                .video,
                                error: RecordingExportError.exportFailed(
                                    writer.error?.localizedDescription ?? "写入视频帧失败。"
                                )
                            )
                            return
                        }
                    } else {
                        videoInput.markAsFinished()
                        completeTrack(.video, error: nil)
                        return
                    }
                }
            }

            private func pumpAudio() {
                guard let aInput = audioInput, let aOutput = audioOutput else {
                    completeTrack(.audio, error: nil)
                    return
                }
                while isTrackActive(.audio), aInput.isReadyForMoreMediaData {
                    if reader.status != .reading {
                        aInput.markAsFinished()
                        completeTrack(.audio, error: nil)
                        return
                    }
                    if let sample = aOutput.copyNextSampleBuffer() {
                        if !aInput.append(sample) {
                            aInput.markAsFinished()
                            completeTrack(
                                .audio,
                                error: RecordingExportError.exportFailed(
                                    writer.error?.localizedDescription ?? "写入音频帧失败。"
                                )
                            )
                            return
                        }
                    } else {
                        aInput.markAsFinished()
                        completeTrack(.audio, error: nil)
                        return
                    }
                }
            }

            private func completeTrack(_ kind: TrackKind, error trackError: Error?) {
                let failFastError: Error?
                let allTracksDone: Bool
                let cont: CheckedContinuation<Void, Error>?

                lock.lock()
                if finished {
                    lock.unlock()
                    return
                }

                switch kind {
                case .video:
                    if videoCompleted {
                        lock.unlock()
                        return
                    }
                    videoCompleted = true
                case .audio:
                    if audioCompleted {
                        lock.unlock()
                        return
                    }
                    audioCompleted = true
                }

                if let trackError {
                    // Fail fast immediately so a stalled sibling track can never hang the export.
                    finished = true
                    failFastError = trackError
                    allTracksDone = false
                    cont = continuation
                    continuation = nil
                } else if videoCompleted && audioCompleted {
                    finished = true
                    failFastError = nil
                    allTracksDone = true
                    cont = continuation
                    continuation = nil
                } else {
                    failFastError = nil
                    allTracksDone = false
                    cont = nil
                }
                lock.unlock()

                if let failFastError, let cont {
                    videoInput.markAsFinished()
                    audioInput?.markAsFinished()
                    reader.cancelReading()
                    writer.cancelWriting()
                    cont.resume(throwing: failFastError)
                    return
                }

                guard allTracksDone, let cont else { return }

                if reader.status == .failed {
                    writer.cancelWriting()
                    cont.resume(
                        throwing: RecordingExportError.exportFailed(
                            reader.error?.localizedDescription ?? "读取源视频流失败。"
                        )
                    )
                    return
                }

                writer.finishWriting { [self] in
                    if self.writer.status == .completed {
                        cont.resume()
                    } else {
                        cont.resume(
                            throwing: RecordingExportError.exportFailed(
                                self.writer.error?.localizedDescription ?? "结束 MP4 封装失败。"
                            )
                        )
                    }
                }
            }
        }

        let pump = TranscodePump(
            reader: reader,
            writer: writer,
            videoOutput: videoOutput,
            videoInput: videoInput,
            audioOutput: audioOutput,
            audioInput: audioInput
        )
        try await pump.run()
    }

    private static func scaledEvenSize(from naturalSize: CGSize, maxLongSide: CGFloat) -> CGSize {
        let absW = max(2, abs(naturalSize.width))
        let absH = max(2, abs(naturalSize.height))
        let longest = max(absW, absH)
        let scale = longest > maxLongSide ? (maxLongSide / longest) : 1.0
        let rawW = max(2, Int((absW * scale).rounded()))
        let rawH = max(2, Int((absH * scale).rounded()))
        let evenW = max(2, rawW - (rawW % 2))
        let evenH = max(2, rawH - (rawH % 2))
        return CGSize(width: evenW, height: evenH)
    }

    private static func estimateGIFFPS(source: CGImageSource, sampleCount: Int) -> Double {
        guard sampleCount > 0 else { return 12.0 }
        var totalDelay: Double = 0
        var counted = 0
        for idx in 0..<sampleCount {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, idx, nil) as? [CFString: Any],
                  let gifDict = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] else {
                continue
            }
            let delay = (gifDict[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                ?? (gifDict[kCGImagePropertyGIFDelayTime] as? Double)
            if let delay, delay > 0.005 {
                totalDelay += delay
                counted += 1
            }
        }
        guard counted > 0 else { return 12.0 }
        let avgDelay = totalDelay / Double(counted)
        return max(4.0, min(24.0, 1.0 / avgDelay))
    }

    private static func prepareStagingURL(
        sourceURL: URL,
        destinationURL: URL
    ) throws -> (stagingURL: URL, needsAtomicReplace: Bool) {
        let fm = FileManager.default
        let destDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        let sourceCanonical = sourceURL.resolvingSymlinksInPath().standardizedFileURL
        let destCanonical = destinationURL.resolvingSymlinksInPath().standardizedFileURL
        let needsReplace = (sourceCanonical == destCanonical) || fm.fileExists(atPath: destinationURL.path)

        if needsReplace {
            let temp = destDir.appendingPathComponent(
                ".snapcast-export-\(UUID().uuidString).\(destinationURL.pathExtension)"
            )
            return (temp, true)
        }
        return (destinationURL, false)
    }

    private static func finalizeOutput(
        stagingURL: URL,
        destinationURL: URL,
        needsAtomicReplace: Bool
    ) throws -> URL {
        guard needsAtomicReplace else { return stagingURL }
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: stagingURL)
        } else {
            try fm.moveItem(at: stagingURL, to: destinationURL)
        }
        return destinationURL
    }
}
