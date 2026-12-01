import Foundation

/// The iPhone as an extra input for a Mac session: its screen is the DualSense touchpad, it has
/// a few buttons, and its gyroscope can stand in for the controller's motion sensors.
///
/// Wire format: fixed 40-byte frames over TCP (Bonjour `_lanplay-pad._tcp`), little-endian:
///   0–1 "LP" · 2 type · 3 flags · 4–7 code (hello) or buttons (state) · 8–9 touch x · 10–11 touch y
///   12–35 gyro x y z (rad/s), accel x y z (g) as Float32 · 36–39 zero
/// The phone says hello with the Mac's 4-digit code; the Mac answers ok or asks for the code
/// (and shows it on its screen). Then the phone sends its state about 60 times a second.
enum CompanionPad {
    static let service = "_lanplay-pad._tcp"
    static let frameSize = 40

    enum Kind: UInt8 { case hello = 1, needCode = 2, ok = 3, state = 4, bye = 5 }

    struct Flags: OptionSet, Equatable {
        let rawValue: UInt8
        static let touching = Flags(rawValue: 1 << 0)
        static let motion = Flags(rawValue: 1 << 1)
    }

    /// What the phone adds to the controller.
    struct State: Equatable {
        var buttons: UInt32 = 0
        var touch: (x: UInt16, y: UInt16)?
        var gyro: SIMD3<Float>?
        var accel: SIMD3<Float>?

        static func == (a: State, b: State) -> Bool {
            a.buttons == b.buttons && a.touch?.x == b.touch?.x && a.touch?.y == b.touch?.y && a.gyro == b.gyro && a.accel == b.accel
        }
    }

    struct Frame: Equatable {
        var kind: Kind
        var flags: Flags = []
        var word: UInt32 = 0          // code (hello) or buttons (state)
        var touchX: UInt16 = 0, touchY: UInt16 = 0
        var gyro = SIMD3<Float>(repeating: 0)
        var accel = SIMD3<Float>(repeating: 0)

        static func hello(code: UInt32) -> Frame { Frame(kind: .hello, word: code) }

        init(kind: Kind, flags: Flags = [], word: UInt32 = 0) {
            self.kind = kind
            self.flags = flags
            self.word = word
        }

        init(state: State) {
            kind = .state
            word = state.buttons
            if let t = state.touch { flags.insert(.touching); touchX = t.x; touchY = t.y }
            if let g = state.gyro, let a = state.accel { flags.insert(.motion); gyro = g; accel = a }
        }

        var state: State {
            State(buttons: word,
                  touch: flags.contains(.touching) ? (touchX, touchY) : nil,
                  gyro: flags.contains(.motion) ? gyro : nil,
                  accel: flags.contains(.motion) ? accel : nil)
        }

        var data: Data {
            var d = Data(count: CompanionPad.frameSize)
            d[0] = 0x4C; d[1] = 0x50; d[2] = kind.rawValue; d[3] = flags.rawValue
            func put<T: FixedWidthInteger>(_ v: T, _ at: Int) {
                withUnsafeBytes(of: v.littleEndian) { d.replaceSubrange(at..<at + MemoryLayout<T>.size, with: $0) }
            }
            put(word, 4); put(touchX, 8); put(touchY, 10)
            for (i, f) in [gyro.x, gyro.y, gyro.z, accel.x, accel.y, accel.z].enumerated() { put(f.bitPattern, 12 + i * 4) }
            return d
        }

        init?(_ d: Data) {
            guard d.count == CompanionPad.frameSize else { return nil }
            let b = [UInt8](d)
            guard b[0] == 0x4C, b[1] == 0x50, let kind = Kind(rawValue: b[2]) else { return nil }
            func u32(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[at + $1]) << (8 * $1) } }
            func u16(_ at: Int) -> UInt16 { UInt16(b[at]) | UInt16(b[at + 1]) << 8 }
            func f(_ at: Int) -> Float { Float(bitPattern: u32(at)) }
            self.kind = kind
            flags = Flags(rawValue: b[3])
            word = u32(4); touchX = u16(8); touchY = u16(10)
            gyro = SIMD3(f(12), f(16), f(20))
            accel = SIMD3(f(24), f(28), f(32))
        }
    }

    /// Phone motion (CoreMotion, device axes; gravity pointing down) → DualSense axes
    /// (x right, y up out of the face, z toward the player; accel +1 g up at rest), for a phone
    /// held in landscape like a controller. `homeRight`: the phone's top points left.
    static func controllerMotion(rotation r: SIMD3<Double>, gravity g: SIMD3<Double>, user u: SIMD3<Double>,
                                 homeRight: Bool) -> (gyro: SIMD3<Float>, accel: SIMD3<Float>) {
        let s: Double = homeRight ? 1 : -1
        func map(_ v: SIMD3<Double>) -> SIMD3<Float> { SIMD3(Float(-s * v.y), Float(v.z), Float(-s * v.x)) }
        return (map(r), map(-(g + u)))
    }

    /// A random 4-digit code, kept for this Mac so a phone pairs once.
    static func storedCode(_ defaults: UserDefaults = .standard) -> UInt32 {
        let key = "companionPadCode"
        if let c = defaults.object(forKey: key) as? Int, (1000...9999).contains(c) { return UInt32(c) }
        let c = Int.random(in: 1000...9999)
        defaults.set(c, forKey: key)
        return UInt32(c)
    }
}
