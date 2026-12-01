import Testing
@testable import LANPlay

@Suite struct HapticsTests {
    @Test func silenceIsNoRumble() {
        var pcm = [Int16](repeating: 0, count: 30 * 2)
        let r = HapticsOutput.rumbleLevels(&pcm, frames: 30)
        #expect(r.left == 0 && r.right == 0)
    }

    @Test func noiseFloorIsIgnored() {
        var pcm = [Int16](repeating: 40, count: 30 * 2) // mean 80 after doubling: under the floor
        #expect(HapticsOutput.rumbleLevels(&pcm, frames: 30).left == 0)
    }

    @Test func strongerSignalIsStrongerRumbleAndSidesAreSeparate() {
        // Left loud, right quiet, as when something hits on the left.
        var pcm: [Int16] = []
        for i in 0..<30 { pcm += [i % 2 == 0 ? 12_000 : -12_000, 1_000] }
        let r = HapticsOutput.rumbleLevels(&pcm, frames: 30)
        #expect(abs(r.left - 24_000 / 65_534) < 0.001)
        #expect(r.right > 0 && r.right < r.left)
    }

    @Test func loudestSignalCapsAtFull() {
        var pcm = [Int16](repeating: .max, count: 30 * 2)
        #expect(HapticsOutput.rumbleLevels(&pcm, frames: 30).left == 1)
    }

    @Test func listsAudioDevicesWithoutCrashing() {
        let devices = HapticsOutput.allOutputDevices()
        print("DEVICES", devices.map { "\($0.name) (\(HapticsOutput.outputChannels($0.id)) ch)" })
        #expect(!devices.isEmpty)
    }
}
