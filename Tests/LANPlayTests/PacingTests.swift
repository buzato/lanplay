import Testing
@testable import LANPlay

@Suite struct PacingTests {
    @Test func thirtyFpsGameInSixtyFpsStream() {
        // Alternating new (~60 KB) and repeated (~300 B) frames, as a 30 fps game streams at 60.
        let d = FrameChangeDetector()
        var changed = 0
        for i in 0..<120 where d.isChanged(size: i % 2 == 0 ? 60_000 : 300) { changed += 1 }
        #expect(changed == 60) // half the frames: ~30 per second
    }

    @Test func sixtyFpsGameCountsEveryFrame() {
        let d = FrameChangeDetector()
        var changed = 0
        for i in 0..<120 where d.isChanged(size: 30_000 + (i % 7) * 2_000) { changed += 1 }
        #expect(changed == 120)
    }

    @Test func smallButRealChangesStillCount() {
        // A quiet scene: small frames, but not repeats.
        let d = FrameChangeDetector()
        var changed = 0
        for _ in 0..<60 where d.isChanged(size: 4_000) { changed += 1 }
        #expect(changed == 60)
    }

    @Test func evenFramesAreRegular() {
        let t = PacingTracker(fps: 60)
        for i in 0..<61 { t.frameShown(at: 10 + Double(i) / 60) }
        #expect(t.take() == 0)
    }

    @Test func bunchedFramesAreIrregular() {
        // Network jitter: frames arrive in pairs (2 ms apart, then 31 ms gap).
        let t = PacingTracker(fps: 60)
        var time = 10.0
        for i in 0..<60 {
            t.frameShown(at: time)
            time += i % 2 == 0 ? 0.002 : 0.0313
        }
        #expect(t.take() > 90)
        #expect(t.take() == 0) // counters reset after each read
    }
}
