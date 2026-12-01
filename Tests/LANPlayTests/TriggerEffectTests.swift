import Testing
@testable import LANPlay

/// Byte layouts follow the DualSense trigger effect format (as produced by
/// Nielk1's TriggerEffectGenerator), minus the leading mode byte.
@Suite struct TriggerEffectTests {
    private func pad(_ bytes: [UInt8]) -> [UInt8] { bytes + [UInt8](repeating: 0, count: 10 - bytes.count) }

    @Test func offAndReset() {
        #expect(TriggerEffect.decode(mode: 0x05, data: pad([])) == .off)
        #expect(TriggerEffect.decode(mode: 0x00, data: pad([])) == .off)
        #expect(TriggerEffect.decode(mode: 0x99, data: pad([1, 2, 3])) == .off)
        #expect(TriggerEffect.decode(mode: 0x21, data: [1, 2]) == .off) // too short
    }

    @Test func feedbackFromZone5AtStrength8() {
        // Feedback(position: 5, strength: 8): zones 5...9 active, each stored as 7 (8 - 1).
        let mask: UInt16 = 0b11111_00000
        var packed: UInt32 = 0
        for z in 5..<10 { packed |= 7 << (z * 3) }
        let data = pad([UInt8(mask & 0xFF), UInt8(mask >> 8),
                        UInt8(packed & 0xFF), UInt8((packed >> 8) & 0xFF), UInt8((packed >> 16) & 0xFF), UInt8(packed >> 24)])
        #expect(TriggerEffect.decode(mode: 0x21, data: data) == .feedback([0, 0, 0, 0, 0, 1, 1, 1, 1, 1]))
    }

    @Test func weaponFromZone2To6() {
        // Weapon(start: 2, end: 6, strength: 4): start and stop bits, strength stored as 3.
        let mask: UInt16 = (1 << 2) | (1 << 6)
        let data = pad([UInt8(mask & 0xFF), UInt8(mask >> 8), 3])
        #expect(TriggerEffect.decode(mode: 0x25, data: data) == .weapon(start: 2 / 9, end: 6 / 9, strength: 0.5))
    }

    @Test func vibrationKeepsFrequency() {
        // Vibration(position: 8, amplitude: 4, frequency: 51)
        let mask: UInt16 = (1 << 8) | (1 << 9)
        let packed: UInt32 = (3 << 24) | (3 << 27)
        var data = pad([UInt8(mask & 0xFF), UInt8(mask >> 8),
                        UInt8(packed & 0xFF), UInt8((packed >> 8) & 0xFF), UInt8((packed >> 16) & 0xFF), UInt8(packed >> 24)])
        data[8] = 51
        #expect(TriggerEffect.decode(mode: 0x26, data: data) == .vibration([0, 0, 0, 0, 0, 0, 0, 0, 0.5, 0.5], frequency: 0.2))
    }

    @Test func vibrationWithoutFrequencyIsOff() {
        let data = pad([0xFF, 0x03, 0xFF, 0xFF, 0xFF, 0x3F])
        #expect(TriggerEffect.decode(mode: 0x26, data: data) == .off)
    }

    @Test func simpleModes() {
        #expect(TriggerEffect.decode(mode: 0x02, data: pad([51, 204, 255])) == .weapon(start: 0.2, end: 0.8, strength: 1))
        #expect(TriggerEffect.decode(mode: 0x12, data: pad([51, 204, 5])) == .weapon(start: 0.2, end: 0.8, strength: 0.5))
        #expect(TriggerEffect.decode(mode: 0x02, data: pad([204, 51, 255])) == .off) // end before start
        #expect(TriggerEffect.decode(mode: 0x11, data: pad([0, 10])) == .feedback([Float](repeating: 1, count: 10)))
        #expect(TriggerEffect.decode(mode: 0x01, data: pad([255, 0])) == .off) // no strength
    }
}
