import CoreGraphics
import Foundation
import CChiaki

/// Keyboard, mouse and trackpad as a controller, merged with the physical gamepad.
///
/// Keyboard and mouse (toggle with ⌘K while streaming; the mouse is captured):
///   WASD left stick · mouse right stick · left click R2 · right click L2
///   Space ✕ · C ○ · R □ · F △ · Q L1 · E R1 · Shift L3 · V R3
///   arrows D-pad · Return Options · Delete Create · Tab touchpad click · P PS
/// Trackpad (when keyboard/mouse is off): one finger is a finger on the DualSense touchpad,
/// and clicking the trackpad clicks the touchpad.
final class DesktopInput {
    /// Sends the merged state to the console.
    var send: ((LPControllerState) -> Void)?
    var mouseSensitivity: Float = 1
    var trackpadAsTouchpad = true

    private(set) var keyboardMouseActive = false
    /// A finger is on the trackpad acting as the controller's touchpad (its cursor moves are not "activity").
    var trackpadTouching: Bool { touch != nil }
    private var pad = LPControllerState()
    private var keys = Set<UInt16>()
    private var shift = false
    private var leftClick = false, rightClick = false
    private var mouseDX: CGFloat = 0, mouseDY: CGFloat = 0
    private var mouseStick: (x: Float, y: Float) = (0, 0)
    private var touch: (x: UInt16, y: UInt16)?
    private var touchClick = false
    private var companion: CompanionPad.State?
    private var timer: Timer?

    static let keyMap: [UInt16: PSButton] = [
        49: .cross, 8: .circle, 15: .square, 3: .triangle,
        12: .l1, 14: .r1, 9: .r3,
        123: .left, 124: .right, 125: .down, 126: .up,
        36: .options, 51: .create, 48: .touchpad, 35: .ps,
    ]
    static let stickKeys: Set<UInt16> = [13, 0, 1, 2] // W A S D

    // MARK: Inputs

    func gamepadChanged(_ state: LPControllerState) {
        pad = state
        emit()
    }

    /// Turns keyboard + mouse on or off. The caller captures/releases the cursor.
    func setKeyboardMouse(_ on: Bool) {
        keyboardMouseActive = on
        keys = []
        leftClick = false
        rightClick = false
        mouseStick = (0, 0)
        timer?.invalidate()
        timer = nil
        if on {
            // Mouse deltas become stick positions at 120 Hz.
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.tick() }
        }
        emit()
    }

    /// Returns true when the key was used (so the view does not beep).
    func key(_ code: UInt16, down: Bool) -> Bool {
        guard keyboardMouseActive, Self.keyMap[code] != nil || Self.stickKeys.contains(code) else { return false }
        if down { keys.insert(code) } else { keys.remove(code) }
        emit()
        return true
    }

    func shiftChanged(_ down: Bool) {
        guard keyboardMouseActive else { return }
        shift = down
        emit()
    }

    func mouseMoved(dx: CGFloat, dy: CGFloat) {
        guard keyboardMouseActive else { return }
        mouseDX += dx
        mouseDY += dy
    }

    func mouseButton(left: Bool, down: Bool) {
        if keyboardMouseActive {
            if left { leftClick = down } else { rightClick = down }
        } else if trackpadAsTouchpad, left {
            touchClick = down
        } else {
            return
        }
        emit()
    }

    /// Normalized trackpad position (0...1, origin bottom-left), or nil when the finger lifts.
    func trackpadTouch(_ point: CGPoint?) {
        guard trackpadAsTouchpad, !keyboardMouseActive else { return }
        touch = point.map { (UInt16(max(0, min(1919, $0.x * 1919))), UInt16(max(0, min(941, (1 - $0.y) * 941)))) }
        emit()
    }

    /// The iPhone companion's buttons, touch and motion; nil when it disconnects.
    func companionChanged(_ state: CompanionPad.State?) {
        guard state != companion else { return }
        companion = state
        emit()
    }

    func reset() {
        setKeyboardMouse(false)
        companion = nil
        touch = nil
        touchClick = false
        pad = LPControllerState()
    }

    // MARK: Merge

    private func tick() {
        let next = Self.stickFromMouse(dx: mouseDX, dy: mouseDY, sensitivity: mouseSensitivity, previous: mouseStick)
        mouseDX = 0
        mouseDY = 0
        if next != mouseStick {
            mouseStick = next
            emit()
        }
    }

    /// Mouse movement over one 1/120 s tick → right-stick position (−1...1). About 12 points of
    /// movement per tick is a full tilt at sensitivity 1. With no movement the stick eases back
    /// to centre over a few ticks instead of snapping, which feels like a real stick.
    static func stickFromMouse(dx: CGFloat, dy: CGFloat, sensitivity: Float,
                               previous: (x: Float, y: Float)) -> (x: Float, y: Float) {
        func axis(_ d: CGFloat, _ prev: Float) -> Float {
            if d == 0 { return abs(prev) < 0.05 ? 0 : prev * 0.5 }
            return max(-1, min(1, Float(d) / 12 * sensitivity))
        }
        return (axis(dx, previous.x), axis(dy, previous.y))
    }

    static func merge(pad: LPControllerState, keys: Set<UInt16>, shift: Bool, leftClick: Bool, rightClick: Bool,
                      mouseStick: (x: Float, y: Float), touch: (x: UInt16, y: UInt16)?, touchClick: Bool,
                      companion: CompanionPad.State? = nil) -> LPControllerState {
        var s = pad
        if let c = companion {
            s.buttons |= c.buttons
            if !s.touch_down, let t = c.touch { s.touch_down = true; s.touch_x = t.x; s.touch_y = t.y }
            // The phone's gyro replaces the controller's while it sends one (aiming with the phone).
            if let g = c.gyro, let a = c.accel {
                (s.gyro_x, s.gyro_y, s.gyro_z) = (g.x, g.y, g.z)
                (s.accel_x, s.accel_y, s.accel_z) = (a.x, a.y, a.z)
            }
        }
        for code in keys { if let b = keyMap[code] { s.buttons |= b.bit } }
        if shift { s.buttons |= PSButton.l3.bit }
        if touchClick { s.buttons |= PSButton.touchpad.bit }
        if leftClick { s.r2 = 255 }
        if rightClick { s.l2 = 255 }

        let kx = (keys.contains(2) ? 1 : 0) - (keys.contains(0) ? 1 : 0)
        let ky = (keys.contains(1) ? 1 : 0) - (keys.contains(13) ? 1 : 0)
        if kx != 0 || ky != 0 {
            let scale: Float = (kx != 0 && ky != 0) ? 0.7071 : 1 // diagonals stay inside the circle
            s.lx = Int16(Float(kx) * scale * 32767)
            s.ly = Int16(Float(ky) * scale * 32767)
        }
        if mouseStick.x != 0 || mouseStick.y != 0 {
            s.rx = Int16(mouseStick.x * 32767)
            s.ry = Int16(mouseStick.y * 32767)
        }
        if !s.touch_down, let t = touch {
            s.touch_down = true
            s.touch_x = t.x
            s.touch_y = t.y
        }
        return s
    }

    private func emit() {
        send?(Self.merge(pad: pad, keys: keys, shift: shift, leftClick: leftClick, rightClick: rightClick,
                         mouseStick: mouseStick, touch: touch, touchClick: touchClick, companion: companion))
    }
}
