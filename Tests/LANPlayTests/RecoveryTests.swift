import AVFoundation
import Testing
@testable import LANPlay

@Suite struct RecoveryTests {
    @Test func droppedSessionRetriesWithBackoff() {
        #expect(StreamSession.recovery(streamed: true, reconnects: 0) == .retry(attempt: 1, delay: .seconds(1)))
        #expect(StreamSession.recovery(streamed: false, reconnects: 1) == .retry(attempt: 2, delay: .seconds(2)))
        #expect(StreamSession.recovery(streamed: false, reconnects: 2) == .retry(attempt: 3, delay: .seconds(4)))
        #expect(StreamSession.recovery(streamed: false, reconnects: 3) == .giveUp)
    }

    @Test func firstConnectionFailureIsShownNotRetried() {
        // Wrong keys or console off: retrying would only hide the real error.
        #expect(StreamSession.recovery(streamed: false, reconnects: 0) == .giveUp)
    }

    @Test func busyConsoleIsRetriedWithLongerWaits() {
        // Right after a session ends the PS5 still holds it for a few seconds ("already in use").
        #expect(StreamSession.recovery(streamed: false, reconnects: 0, consoleBusy: true)
                == .retry(attempt: 1, delay: .seconds(2)))
        #expect(StreamSession.recovery(streamed: false, reconnects: 2, consoleBusy: true)
                == .retry(attempt: 3, delay: .seconds(8)))
        #expect(StreamSession.recovery(streamed: false, reconnects: 3, consoleBusy: true) == .giveUp)
    }

}

@Suite struct SpatialAudioTests {
    @Test func stereoBecomesTwoSpatialSources() {
        let out = AudioOutput(spatial: true)
        out.configure(channels: 2, rate: 48_000)
        #expect(out.isSpatialActive)
        var pcm = [Int16](repeating: 1000, count: 480 * 2)
        out.push(&pcm, frames: 480)
        #expect(abs(out.bufferedMs - 10) < 0.5)
        out.stop()
    }

    @Test func plainModeStaysPlain() {
        let out = AudioOutput(spatial: false)
        out.configure(channels: 2, rate: 48_000)
        #expect(!out.isSpatialActive)
        out.stop()
    }

    @Test func bufferIsCappedSoAudioNeverLags() {
        let out = AudioOutput(spatial: true)
        out.configure(channels: 2, rate: 48_000)
        var pcm = [Int16](repeating: 0, count: 48_000 * 2)
        out.push(&pcm, frames: 48_000) // 1 s arrives at once
        #expect(out.bufferedMs <= 30.5)  // trimmed back to the 30 ms target
        out.stop()
    }
}

@Suite struct AudioBufferTests {
    @Test func bufferSettingSetsWhereLateAudioIsTrimmed() {
        for ms in [20, 60] {
            let out = AudioOutput(spatial: false, bufferMs: ms)
            out.configure(channels: 2, rate: 48_000)
            var pcm = [Int16](repeating: 0, count: 48_000 * 2)
            out.push(&pcm, frames: 48_000) // 1 s arrives at once
            // Trimmed back to the chosen target. The live output may already have played a few ms
            // between the push and this read, so allow it to sit a little under, never over.
            #expect(out.bufferedMs <= Double(ms) + 1)
            #expect(out.bufferedMs > Double(ms) - 15)
            out.stop()
        }
    }
}
