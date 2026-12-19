import CoreMedia
import Testing
@testable import SnapCastCore

@Suite("PauseTimeline Tests")
struct PauseTimelineTests {

    private func sec(_ value: Double) -> CMTime {
        CMTime(seconds: value, preferredTimescale: 600)
    }

    @Test("Multi-pause monotonic PTS adjustment and active elapsed duration")
    func multiPauseMonotonicPTSAndElapsedDuration() throws {
        var timeline = PauseTimeline()
        #expect(!timeline.isPaused)
        #expect(abs(timeline.elapsedSeconds(at: sec(100)) - 0.0) < 1e-6)

        // Segment 1: 100.0 -> 102.0 (active 0.0 -> 2.0)
        let rawT0 = timeline.adjust(sampleTime: sec(100.0))
        let t0 = try #require(rawT0)
        #expect(abs(CMTimeGetSeconds(t0) - 0.0) < 1e-6)

        let rawT1 = timeline.adjust(sampleTime: sec(101.5))
        let t1 = try #require(rawT1)
        #expect(abs(CMTimeGetSeconds(t1) - 1.5) < 1e-6)
        #expect(abs(timeline.elapsedSeconds(at: sec(102.0)) - 2.0) < 1e-6)

        // Pause #1: 102.0 -> 107.0 (5.0s paused)
        timeline.pause(at: sec(102.0))
        #expect(timeline.isPaused)
        #expect(timeline.adjust(sampleTime: sec(103.0)) == nil)
        #expect(timeline.adjust(sampleTime: sec(106.5)) == nil)
        #expect(abs(timeline.elapsedSeconds(at: sec(105.0)) - 2.0) < 1e-6)

        // Resume #1 at 107.0
        timeline.resume(at: sec(107.0))
        #expect(!timeline.isPaused)

        // Stale sample from during pause is rejected
        #expect(timeline.adjust(sampleTime: sec(106.9)) == nil)

        // Segment 2: 107.5 -> active 2.5s (107.5 - 100.0 - 5.0)
        let rawT2 = timeline.adjust(sampleTime: sec(107.5))
        let t2 = try #require(rawT2)
        #expect(abs(CMTimeGetSeconds(t2) - 2.5) < 1e-6)
        #expect(CMTimeGetSeconds(t2) > CMTimeGetSeconds(t1))

        // Pause #2: 110.0 -> 114.0 (4.0s paused; total paused = 9.0s)
        timeline.pause(at: sec(110.0))
        timeline.pause(at: sec(111.0)) // idempotent duplicate pause
        #expect(abs(timeline.elapsedSeconds(at: sec(113.0)) - 5.0) < 1e-6)

        timeline.resume(at: sec(114.0))
        timeline.resume(at: sec(115.0)) // idempotent duplicate resume

        // Segment 3: 116.0 -> active 7.0s (116.0 - 100.0 - 9.0)
        let rawT3 = timeline.adjust(sampleTime: sec(116.0))
        let t3 = try #require(rawT3)
        #expect(abs(CMTimeGetSeconds(t3) - 7.0) < 1e-6)
        #expect(CMTimeGetSeconds(t3) > CMTimeGetSeconds(t2))
        #expect(abs(timeline.elapsedSeconds(at: sec(116.0)) - 7.0) < 1e-6)

        // Reset restores clean initial state
        timeline.reset()
        #expect(!timeline.isPaused)
        #expect(abs(timeline.elapsedSeconds(at: sec(200.0)) - 0.0) < 1e-6)
        let rawAfterReset = timeline.adjust(sampleTime: sec(200.0))
        let afterReset = try #require(rawAfterReset)
        #expect(abs(CMTimeGetSeconds(afterReset) - 0.0) < 1e-6)
    }

    @Test("Pause before first sample does not offset initial zero timestamp")
    func pauseBeforeFirstSampleDoesNotOffsetStart() throws {
        var timeline = PauseTimeline()
        timeline.pause(at: sec(10.0))
        #expect(timeline.adjust(sampleTime: sec(12.0)) == nil)
        timeline.resume(at: sec(15.0))

        let rawFirst = timeline.adjust(sampleTime: sec(16.0))
        let first = try #require(rawFirst)
        #expect(abs(CMTimeGetSeconds(first) - 0.0) < 1e-6)
    }
}
