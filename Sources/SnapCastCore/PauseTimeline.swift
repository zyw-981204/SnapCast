import CoreMedia
import Foundation

/// Tracks pause/resume intervals during screen recording and shifts sample presentation timestamps
/// so recorded output starts at `CMTime.zero` and progresses seamlessly across any number of pauses.
public struct PauseTimeline: Sendable {
    public private(set) var isPaused: Bool = false

    private var startTime: CMTime?
    private var pauseStartTime: CMTime?
    private var lastResumeTime: CMTime?
    private var lastAcceptedRawTime: CMTime?
    private var accumulatedPauseDuration: CMTime = .zero

    public init() {}

    public mutating func reset() {
        isPaused = false
        startTime = nil
        pauseStartTime = nil
        lastResumeTime = nil
        lastAcceptedRawTime = nil
        accumulatedPauseDuration = .zero
    }

    public mutating func pause(at time: CMTime) {
        guard !isPaused, time.isValid, time.isNumeric else {
            return
        }
        isPaused = true
        if let lastRaw = lastAcceptedRawTime, CMTimeCompare(time, lastRaw) < 0 {
            pauseStartTime = lastRaw
        } else {
            pauseStartTime = time
        }
    }

    public mutating func resume(at time: CMTime) {
        guard isPaused, time.isValid, time.isNumeric else {
            return
        }
        if let pStart = pauseStartTime, startTime != nil {
            let delta = CMTimeSubtract(time, pStart)
            if delta.isValid, delta.isNumeric, CMTimeCompare(delta, .zero) > 0 {
                accumulatedPauseDuration = CMTimeAdd(accumulatedPauseDuration, delta)
            }
        }
        pauseStartTime = nil
        lastResumeTime = time
        isPaused = false
    }

    /// Maps an incoming stream sample timestamp onto the continuous recording timeline starting at `CMTime.zero`.
    /// Returns `nil` while paused, for invalid timestamps, for stale samples captured prior to the latest resume,
    /// or for pre-session samples earlier than the first accepted sample.
    public mutating func adjust(sampleTime: CMTime) -> CMTime? {
        guard !isPaused, sampleTime.isValid, sampleTime.isNumeric else {
            return nil
        }

        if let resumeTime = lastResumeTime, CMTimeCompare(sampleTime, resumeTime) < 0 {
            return nil
        }

        let origin: CMTime
        if let existingStart = startTime {
            origin = existingStart
        } else {
            startTime = sampleTime
            origin = sampleTime
        }

        let elapsed = CMTimeSubtract(sampleTime, origin)
        let adjusted = CMTimeSubtract(elapsed, accumulatedPauseDuration)

        guard adjusted.isValid, adjusted.isNumeric, CMTimeCompare(adjusted, .zero) >= 0 else {
            return nil
        }

        if let prevRaw = lastAcceptedRawTime {
            if CMTimeCompare(sampleTime, prevRaw) > 0 {
                lastAcceptedRawTime = sampleTime
            }
        } else {
            lastAcceptedRawTime = sampleTime
        }

        return adjusted
    }

    /// Returns active (non-paused) elapsed recording duration in seconds at clock time `now`.
    public func elapsedSeconds(at now: CMTime) -> Double {
        guard let origin = startTime, now.isValid, now.isNumeric else {
            return 0.0
        }
        let effectiveNow = isPaused ? (pauseStartTime ?? now) : now
        let rawElapsed = CMTimeSubtract(effectiveNow, origin)
        let activeDuration = CMTimeSubtract(rawElapsed, accumulatedPauseDuration)
        let seconds = CMTimeGetSeconds(activeDuration)
        guard seconds.isFinite else {
            return 0.0
        }
        return max(0.0, seconds)
    }
}
