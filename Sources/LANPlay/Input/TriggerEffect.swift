import GameController

/// An adaptive trigger effect sent by the console.
///
/// The PS5 sends the raw DualSense trigger bytes (mode + 10 parameter bytes). macOS does not
/// let apps write those to the controller, so they are decoded here and replayed through
/// `GCDualSenseAdaptiveTrigger`. Positions and strengths are normalized to 0...1.
enum TriggerEffect: Equatable {
    case off
    /// Resistance per zone (10 zones from rest to fully pressed).
    case feedback([Float])
    /// Resistance between two points that gives way past `end`, like a gun trigger.
    case weapon(start: Float, end: Float, strength: Float)
    /// Vibration amplitude per zone, at a frequency from 0 to 1.
    case vibration([Float], frequency: Float)

    static let zones = 10

    static func decode(mode: UInt8, data: [UInt8]) -> TriggerEffect {
        guard data.count >= 10 else { return .off }
        func u16(_ i: Int) -> UInt16 { UInt16(data[i]) | UInt16(data[i + 1]) << 8 }
        func u32(_ i: Int) -> UInt32 {
            UInt32(data[i]) | UInt32(data[i + 1]) << 8 | UInt32(data[i + 2]) << 16 | UInt32(data[i + 3]) << 24
        }
        /// Zones are a bitmask: bit n set means zone n takes part.
        func activeZones(_ mask: UInt16) -> [Int] { (0..<zones).filter { mask & (1 << $0) != 0 } }
        /// Per-zone levels are packed 3 bits each and stored as (level - 1), so 0...7 means 1...8.
        func level(_ packed: UInt32, _ zone: Int) -> Float { Float((packed >> (zone * 3)) & 7 + 1) / 8 }
        func pos(_ zone: Int) -> Float { Float(zone) / Float(zones - 1) }
        func byte(_ v: UInt8) -> Float { Float(v) / 255 }
        /// Frequencies come in Hz (up to 255); the Apple API wants 0...1.
        func freq(_ v: UInt8) -> Float { min(1, Float(v) / 255) }

        switch mode {
        case 0x21: // Feedback
            let mask = u16(0), packed = u32(2)
            var strengths = [Float](repeating: 0, count: zones)
            for z in activeZones(mask) { strengths[z] = level(packed, z) }
            return strengths.allSatisfy { $0 == 0 } ? .off : .feedback(strengths)

        case 0x25, 0x22: // Weapon, Bow (bow's snap-back has no Apple equivalent)
            let z = activeZones(u16(0))
            guard let first = z.first, let last = z.last, last > first else { return .off }
            let strength = mode == 0x25 ? Float(data[2] & 7 + 1) / 8 : Float(u16(2) & 7 + 1) / 8
            return .weapon(start: pos(first), end: pos(last), strength: strength)

        case 0x26: // Vibration
            let mask = u16(0), packed = u32(2)
            var amps = [Float](repeating: 0, count: zones)
            for z in activeZones(mask) { amps[z] = level(packed, z) }
            guard data[8] > 0, amps.contains(where: { $0 > 0 }) else { return .off }
            return .vibration(amps, frequency: freq(data[8]))

        case 0x23, 0x27: // Galloping, Machine: rhythmic patterns, approximated as vibration
            let z = activeZones(u16(0))
            guard let first = z.first, let last = z.last, data[3] > 0 else { return .off }
            let amp = Float(max(data[2] & 7, (data[2] >> 3) & 7) + 1) / 8
            var amps = [Float](repeating: 0, count: zones)
            for i in first...last { amps[i] = amp }
            return .vibration(amps, frequency: freq(data[3]))

        case 0x01, 0x11: // Simple / limited feedback: position, strength
            let strength = mode == 0x11 ? min(1, Float(data[1]) / 10) : byte(data[1])
            guard strength > 0 else { return .off }
            let start = Int((byte(data[0]) * Float(zones - 1)).rounded())
            var strengths = [Float](repeating: 0, count: zones)
            for i in start..<zones { strengths[i] = strength }
            return .feedback(strengths)

        case 0x02, 0x12: // Simple / limited weapon: start, end, strength
            let strength = mode == 0x12 ? min(1, Float(data[2]) / 10) : byte(data[2])
            guard strength > 0, data[1] > data[0] else { return .off }
            return .weapon(start: byte(data[0]), end: byte(data[1]), strength: strength)

        case 0x06: // Simple vibration: frequency, amplitude, position
            guard data[0] > 0, data[1] > 0 else { return .off }
            let start = Int((byte(data[2]) * Float(zones - 1)).rounded())
            var amps = [Float](repeating: 0, count: zones)
            for i in start..<zones { amps[i] = byte(data[1]) }
            return .vibration(amps, frequency: freq(data[0]))

        default: // 0x00 / 0x05 reset, and anything unknown
            return .off
        }
    }

    func apply(to trigger: GCDualSenseAdaptiveTrigger) {
        switch self {
        case .off:
            trigger.setModeOff()
        case .feedback(let strengths):
            var s = GCDualSenseAdaptiveTrigger.PositionalResistiveStrengths()
            withUnsafeMutableBytes(of: &s.values) { raw in
                let f = raw.bindMemory(to: Float.self)
                for i in 0..<min(f.count, strengths.count) { f[i] = strengths[i] }
            }
            trigger.setModeFeedback(resistiveStrengths: s)
        case .weapon(let start, let end, let strength):
            trigger.setModeWeaponWithStartPosition(start, endPosition: end, resistiveStrength: strength)
        case .vibration(let amps, let frequency):
            var a = GCDualSenseAdaptiveTrigger.PositionalAmplitudes()
            withUnsafeMutableBytes(of: &a.values) { raw in
                let f = raw.bindMemory(to: Float.self)
                for i in 0..<min(f.count, amps.count) { f[i] = amps[i] }
            }
            trigger.setModeVibration(amplitudes: a, frequency: frequency)
        }
    }
}
