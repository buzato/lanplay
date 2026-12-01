import Foundation

/// App shortcuts on the controller: hold PS and press another button.
enum HotkeyAction: Equatable {
    case toggleOverlay   // PS + Options
    case screenshot      // PS + Create
    case toggleFullScreen // PS + △
    case endSession      // PS + ○
    case toggleMicrophone // PS + □
    case cycleInterpolation // PS + R1
    case quickMenu        // PS + L1
    case saveClip         // PS + ✕
}

/// Holds the PS button back until it is clear whether it starts a shortcut.
///
/// - PS + another button: the shortcut fires and neither press reaches the console.
/// - PS alone: on release, the console gets a short PS press (tap), so the PS menu still opens.
///   The press arrives when PS is released instead of when it is pressed; holding PS alone for
///   ~1 s (the console's long-press) is passed through as a hold once it lasts that long.
struct HotkeyFilter {
    static let combos: [PSButton: HotkeyAction] = [
        .options: .toggleOverlay,
        .create: .screenshot,
        .triangle: .toggleFullScreen,
        .circle: .endSession,
        .square: .toggleMicrophone,
        .r1: .cycleInterpolation,
        .l1: .quickMenu,
        .cross: .saveClip,
    ]
    static let holdThreshold: TimeInterval = 0.8

    private var psDownAt: TimeInterval?
    private var comboUsed = false
    private var passingHold = false
    /// Buttons already held for the game when PS went down (✕ to run, L1 to aim): they are not
    /// part of a shortcut, keep reaching the console, and do not stop a PS tap.
    private var heldBeforePS: Set<PSButton> = []

    struct Output: Equatable {
        /// Buttons to send to the console now.
        var pressed: Set<PSButton>
        var action: HotkeyAction?
        /// PS was tapped alone: send a PS press now and release it shortly after.
        var tapPS = false
    }

    mutating func filter(_ pressed: Set<PSButton>, now: TimeInterval) -> Output {
        var out = pressed
        let psHeld = pressed.contains(.ps)
        var action: HotkeyAction?
        var tap = false

        if psHeld {
            if psDownAt == nil {
                psDownAt = now
                comboUsed = false
                passingHold = false
                heldBeforePS = pressed.subtracting([.ps])
            }
            heldBeforePS.formIntersection(pressed) // let go of while PS is held: free to combine again
            let fresh = pressed.subtracting(heldBeforePS)
            if !passingHold {
                out.remove(.ps)
                for (button, a) in Self.combos where fresh.contains(button) {
                    if !comboUsed { action = a }
                    comboUsed = true
                }
                if comboUsed {
                    for button in Self.combos.keys where !heldBeforePS.contains(button) { out.remove(button) }
                } else if let start = psDownAt, now - start >= Self.holdThreshold, fresh == [.ps] {
                    passingHold = true // a long press meant for the console
                    out.insert(.ps)
                }
            }
        } else if psDownAt != nil {
            if !comboUsed, !passingHold { tap = true }
            psDownAt = nil
            comboUsed = false
            passingHold = false
            heldBeforePS = []
        }
        return Output(pressed: out, action: action, tapPS: tap)
    }
}
