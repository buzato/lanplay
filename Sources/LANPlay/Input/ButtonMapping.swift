import Foundation

/// A DualSense button, used both for what is physically pressed and for what the console receives.
enum PSButton: String, Codable, CaseIterable, Identifiable {
    case cross, circle, square, triangle
    case l1, r1, l2, r2, l3, r3
    case up, down, left, right
    case options, create, ps, touchpad
    case none

    var id: String { rawValue }

    var label: String {
        switch self {
        case .cross: "✕ Xis"
        case .circle: "○ Bola"
        case .square: "□ Quadrado"
        case .triangle: "△ Triângulo"
        case .l1: "L1"
        case .r1: "R1"
        case .l2: "L2"
        case .r2: "R2"
        case .l3: "L3 (analógico esquerdo)"
        case .r3: "R3 (analógico direito)"
        case .up: "Direcional ↑"
        case .down: "Direcional ↓"
        case .left: "Direcional ←"
        case .right: "Direcional →"
        case .options: "Options"
        case .create: "Create"
        case .ps: "PS"
        case .touchpad: "Clique do touchpad"
        case .none: "Nada (desativado)"
        }
    }

    /// Bit in ChiakiControllerButton. L2/R2 are analog and handled apart.
    var bit: UInt32 {
        switch self {
        case .cross: 1 << 0
        case .circle: 1 << 1
        case .square: 1 << 2
        case .triangle: 1 << 3
        case .left: 1 << 4
        case .right: 1 << 5
        case .up: 1 << 6
        case .down: 1 << 7
        case .l1: 1 << 8
        case .r1: 1 << 9
        case .l3: 1 << 10
        case .r3: 1 << 11
        case .options: 1 << 12
        case .create: 1 << 13
        case .touchpad: 1 << 14
        case .ps: 1 << 15
        case .l2, .r2, .none: 0
        }
    }

    /// Buttons the user can remap (everything but "none").
    static var physical: [PSButton] { allCases.filter { $0 != .none } }
}

/// Physical button → button sent to the console. Missing entries map to themselves.
struct ButtonMapping: Codable, Hashable {
    var remap: [PSButton: PSButton] = [:]

    func target(of button: PSButton) -> PSButton { remap[button] ?? button }

    var isDefault: Bool { remap.allSatisfy { $0.key == $0.value } }

    /// Applies the mapping. `l2`/`r2` are the analog trigger values (0...255); a trigger counts as
    /// "pressed" past half travel when it is remapped to a digital button. A digital button mapped
    /// onto L2/R2 presses that trigger fully.
    func apply(pressed: Set<PSButton>, l2: UInt8, r2: UInt8) -> (buttons: UInt32, l2: UInt8, r2: UInt8) {
        var buttons: UInt32 = 0
        var outL2: UInt8 = 0, outR2: UInt8 = 0

        // Analog triggers that keep their place pass their full range through.
        if target(of: .l2) == .l2 { outL2 = l2 }
        if target(of: .r2) == .r2 { outR2 = r2 }

        var down = pressed
        if l2 > 127 { down.insert(.l2) }
        if r2 > 127 { down.insert(.r2) }

        for physical in down {
            let t = target(of: physical)
            switch t {
            case .none:
                continue
            case .l2:
                if physical != .l2 { outL2 = 255 }
            case .r2:
                if physical != .r2 { outR2 = 255 }
            default:
                buttons |= t.bit
            }
        }
        return (buttons, outL2, outR2)
    }
}
