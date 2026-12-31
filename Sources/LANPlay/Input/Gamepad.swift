import CoreHaptics
import QuartzCore
import GameController
import CChiaki

/// Reads the DualSense (or any extended gamepad) through GameController and
/// forwards every change straight to the session, without a polling loop.
final class Gamepad: ObservableObject {
    var onChange: ((LPControllerState) -> Void)?
    @Published private(set) var name: String?
    /// Charge of the connected controller (nil when it does not report one, e.g. some USB pads).
    @Published private(set) var battery: Battery?
    private var batteryTimer: Timer?
    private var controller: GCController?
    private var motors: [RumbleMotor] = []
    private var consoleRumble: (Float, Float) = (0, 0)
    private var signalRumble: (Float, Float) = (0, 0)
    private var observers: [NSObjectProtocol] = []

    init() {
        GCController.shouldMonitorBackgroundEvents = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] n in
            self?.attach(n.object as? GCController)
        })
        observers.append(center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] n in
            if (n.object as? GCController) === self?.controller { self?.attach(GCController.controllers().first) }
        })
        attach(GCController.controllers().first)
        GCController.startWirelessControllerDiscovery {}
        // The charge moves slowly; a reading every 30 s is plenty.
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.readBattery() }
    }

    struct Battery: Equatable {
        var level: Float      // 0...1
        var charging: Bool
        var full: Bool
        var percent: Int { Int((level * 100).rounded()) }
        var label: String { full ? "cheia" : "\(percent) %\(charging ? " ⚡" : "")" }
        /// Low enough to warn about: under 15 % and not on the cable.
        var low: Bool { !charging && !full && level < 0.15 }
    }

    private func readBattery() {
        guard let b = controller?.battery, b.batteryState != .unknown || b.batteryLevel > 0 else {
            if battery != nil { battery = nil }
            return
        }
        let next = Battery(level: b.batteryLevel, charging: b.batteryState == .charging, full: b.batteryState == .full)
        if next != battery { battery = next }
    }

    deinit {
        batteryTimer?.invalidate()
        observers.forEach(NotificationCenter.default.removeObserver)
        GCController.stopWirelessControllerDiscovery()
    }

    /// Physical → console button remapping.
    var mapping = ButtonMapping()

    // MARK: Light bar

    /// What the controller's light shows.
    var lightMode: LightMode = .console { didSet { applyLight() } }
    /// Fixed colour (0...1 RGB), also shown outside sessions in "console" mode.
    var lightColor: SIMD3<Float> = SIMD3(0, 0.35, 1) { didSet { applyLight() } }
    private var consoleColor: SIMD3<Float>?

    /// The game changed the light bar (player colour, health, police sirens...).
    func consoleLightChanged(red: UInt8, green: UInt8, blue: UInt8) {
        consoleColor = SIMD3(Float(red), Float(green), Float(blue)) / 255
        applyLight()
    }

    /// Back to the user's colour when a session ends.
    func restoreLight() {
        consoleColor = nil
        applyLight()
    }

    private func applyLight() {
        guard let light = controller?.light else { return }
        let c: SIMD3<Float> = switch lightMode {
        case .console: consoleColor ?? lightColor
        case .custom: lightColor
        case .off: .zero
        }
        light.color = GCColor(red: c.x, green: c.y, blue: c.z)
    }

    /// Motion sensors drain the battery, so they only run during a session.
    var motionEnabled = false {
        didSet { updateMotion() }
    }

    private func attach(_ c: GCController?) {
        controller?.extendedGamepad?.valueChangedHandler = nil
        controller?.motion?.valueChangedHandler = nil
        controller = c
        name = c?.vendorName
        readBattery()
        motors.forEach { $0.stop() }
        motors = []
        guard let pad = c?.extendedGamepad else { return }
        // Keep the PS / Create buttons for the console instead of macOS shortcuts.
        pad.buttonHome?.preferredSystemGestureState = .disabled
        pad.buttonOptions?.preferredSystemGestureState = .disabled
        pad.valueChangedHandler = { [weak self] _, _ in self?.emit() }
        c?.motion?.valueChangedHandler = { [weak self] _ in self?.emit() }
        updateMotion()
        applyLight()
        if let haptics = c?.haptics {
            // Left handle: heavy low-frequency motor. Right handle: lighter high-frequency one.
            for (locality, sharpness) in [(GCHapticsLocality.leftHandle, Float(0.2)), (.rightHandle, Float(0.7))] {
                if let engine = haptics.createEngine(withLocality: locality) {
                    motors.append(RumbleMotor(engine: engine, sharpness: sharpness))
                }
            }
        }
    }

    private func updateMotion() {
        guard let motion = controller?.motion, motion.sensorsRequireManualActivation else { return }
        motion.sensorsActive = motionEnabled
    }

    /// App shortcut pressed on the controller (PS + button).
    var onHotkey: ((HotkeyAction) -> Void)?
    private var hotkeys = HotkeyFilter()
    private var holdCheckPending = false

    /// While set, controller presses answer an app dialog instead of reaching the console.
    /// Gets each newly pressed button; the console is sent an idle controller meanwhile.
    var dialogHandler: ((PSButton) -> Void)? {
        didSet {
            stickSideways = false
            if dialogHandler != nil { onChange?(Self.idle) }
        }
    }
    /// The left stick also goes left and right. Off in the quick menu, where they run the line: set it after the handler.
    var stickSideways = false
    private var lastPhysical = Set<PSButton>()
    private var lastStick: PSButton?

    /// The left stick as an arrow in menus. It has to come back further than it went, so one push is one step.
    static func stickDirection(x: Float, y: Float, last: PSButton?) -> PSButton? {
        guard max(abs(x), abs(y)) > (last == nil ? 0.6 : 0.35) else { return nil }
        if let last { return last }
        return abs(x) > abs(y) ? (x < 0 ? .left : .right) : (y < 0 ? .down : .up)
    }

    private static var idle: LPControllerState {
        var s = LPControllerState()
        s.buttons = 0
        return s
    }

    private func emit() {
        guard let pad = controller?.extendedGamepad else { return }
        let physical = Self.pressedButtons(pad)
        let newlyPressed = physical.subtracting(lastPhysical)
        lastPhysical = physical
        let stick = Self.stickDirection(x: pad.leftThumbstick.xAxis.value, y: pad.leftThumbstick.yAxis.value, last: lastStick)
        let pushed = stick != lastStick ? stick : nil
        lastStick = stick
        if let dialogHandler {
            // Only fresh presses count, so the ○ of PS + ○ that opened the dialog does not answer it.
            newlyPressed.sorted { $0.rawValue < $1.rawValue }.forEach(dialogHandler)
            if let pushed, stickSideways || pushed == .up || pushed == .down { dialogHandler(pushed) }
            return
        }
        let result = hotkeys.filter(physical, now: CACurrentMediaTime())
        if let action = result.action { onHotkey?(action) }
        if physical.contains(.ps), !holdCheckPending {
            // Nothing else may change while PS is held, so look again once a long press is possible.
            holdCheckPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + HotkeyFilter.holdThreshold + 0.05) { [weak self] in
                self?.holdCheckPending = false
                self?.emit()
            }
        }
        let motion = motionEnabled ? controller?.motion : nil
        if result.tapPS {
            onChange?(Self.state(from: pad, pressed: result.pressed.union([.ps]), motion: motion, mapping: mapping))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.emit() }
            return
        }
        onChange?(Self.state(from: pad, pressed: result.pressed, motion: motion, mapping: mapping))
    }

    /// Sends the console a short PS press (its quick menu), for when the shortcut filter is in the way.
    func sendPSTap() {
        if let pad = controller?.extendedGamepad {
            onChange?(Self.state(from: pad, pressed: Self.pressedButtons(pad).union([.ps]), motion: nil, mapping: mapping))
        } else {
            var s = Self.idle
            s.buttons |= PSButton.ps.bit
            onChange?(s)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            if self.controller?.extendedGamepad != nil { self.emit() } else { self.onChange?(Self.idle) }
        }
    }

    /// Applies the console's adaptive trigger effects (L2, R2).
    func setTriggerEffects(left: TriggerEffect, right: TriggerEffect) {
        guard let ds = controller?.extendedGamepad as? GCDualSenseGamepad else { return }
        left.apply(to: ds.leftTrigger)
        right.apply(to: ds.rightTrigger)
    }

    /// Local check without the console: R2 stiff like a gun trigger, L2 vibrating, for 5 seconds.
    func testTriggers() {
        let amps = [Float](repeating: 0, count: 5) + [Float](repeating: 0.8, count: 5)
        setTriggerEffects(left: .vibration(amps, frequency: 0.15),
                          right: .weapon(start: 0.2, end: 0.6, strength: 1))
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.resetTriggers() }
    }

    /// Releases the triggers so they are not left stiff after a session.
    func resetTriggers() {
        setTriggerEffects(left: .off, right: .off)
    }

    /// Classic rumble event from the console: left = low frequency motor, right = high (0...255).
    /// The level holds until the console sends the next one.
    func rumble(left: Int, right: Int) {
        consoleRumble = (Float(left) / 255, Float(right) / 255)
        updateMotors()
    }

    /// Rumble derived from the DualSense haptics signal, used when that signal cannot reach the
    /// actuators directly (Bluetooth). Called for every haptics frame, silent ones included.
    func signalRumble(left: Float, right: Float) {
        signalRumble = (left, right)
        updateMotors()
    }

    func stopRumble() {
        consoleRumble = (0, 0)
        signalRumble = (0, 0)
        motors.forEach { $0.stop() }
    }

    private func updateMotors() {
        let levels = [max(consoleRumble.0, signalRumble.0), max(consoleRumble.1, signalRumble.1)]
        for (motor, level) in zip(motors, levels) { motor.set(level) }
    }

    /// Physical buttons held right now, named as DualSense buttons for any controller.
    static func pressedButtons(_ pad: GCExtendedGamepad) -> Set<PSButton> {
        var pressed = Set<PSButton>()
        func on(_ isPressed: Bool, _ button: PSButton) { if isPressed { pressed.insert(button) } }
        on(pad.buttonA.isPressed, .cross)
        on(pad.buttonB.isPressed, .circle)
        on(pad.buttonX.isPressed, .square)
        on(pad.buttonY.isPressed, .triangle)
        on(pad.dpad.left.isPressed, .left)
        on(pad.dpad.right.isPressed, .right)
        on(pad.dpad.up.isPressed, .up)
        on(pad.dpad.down.isPressed, .down)
        on(pad.leftShoulder.isPressed, .l1)
        on(pad.rightShoulder.isPressed, .r1)
        on(pad.leftThumbstickButton?.isPressed ?? false, .l3)
        on(pad.rightThumbstickButton?.isPressed ?? false, .r3)
        on(pad.buttonMenu.isPressed, .options)               // Options / Xbox Menu
        on(pad.buttonOptions?.isPressed ?? false, .create)   // Create / Share / Xbox View
        on(pad.buttonHome?.isPressed ?? false, .ps)          // PS / Xbox guide
        if let ds = pad as? GCDualSenseGamepad { on(ds.touchpadButton.isPressed, .touchpad) }
        if let ds4 = pad as? GCDualShockGamepad { on(ds4.touchpadButton.isPressed, .touchpad) }
        // Xbox Series has a Share button but no touchpad: it clicks the touchpad.
        if let xbox = pad as? GCXboxGamepad { on(xbox.buttonShare?.isPressed ?? false, .touchpad) }
        return pressed
    }

    /// Touchpad finger position for DualSense and DualShock 4, in the console's 1920×942 space.
    private static func touch(_ pad: GCExtendedGamepad) -> (x: UInt16, y: UInt16)? {
        let finger: GCControllerDirectionPad
        if let ds = pad as? GCDualSenseGamepad { finger = ds.touchpadPrimary }
        else if let ds4 = pad as? GCDualShockGamepad { finger = ds4.touchpadPrimary }
        else { return nil }
        let x = finger.xAxis.value, y = finger.yAxis.value
        guard x != 0 || y != 0 else { return nil }
        return (UInt16(max(0, min(1919, (x + 1) / 2 * 1919))),
                UInt16(max(0, min(941, (1 - (y + 1) / 2) * 941))))
    }

    static func state(from pad: GCExtendedGamepad, pressed: Set<PSButton>? = nil, motion: GCMotion? = nil,
                      mapping: ButtonMapping = ButtonMapping()) -> LPControllerState {
        var s = LPControllerState()
        if let motion, motion.hasRotationRate {
            // GameController reports acceleration with gravity pointing down (-1 g on the up axis);
            // chiaki expects the SDL convention (+1 g up), on the same right-handed axes.
            // Measured on a DualSense: about 140 samples per second.
            let a = motion.acceleration
            s.has_motion = true
            s.accel_x = Float(-a.x)
            s.accel_y = Float(-a.y)
            s.accel_z = Float(-a.z)
            let r = motion.rotationRate
            s.gyro_x = Float(r.x)
            s.gyro_y = Float(r.y)
            s.gyro_z = Float(r.z)
        }
        if let t = touch(pad) {
            s.touch_down = true
            s.touch_x = t.x
            s.touch_y = t.y
        }
        let mapped = mapping.apply(pressed: pressed ?? pressedButtons(pad),
                                   l2: UInt8(max(0, min(255, pad.leftTrigger.value * 255))),
                                   r2: UInt8(max(0, min(255, pad.rightTrigger.value * 255))))
        s.buttons = mapped.buttons
        s.l2 = mapped.l2
        s.r2 = mapped.r2
        s.lx = axis(pad.leftThumbstick.xAxis.value)
        s.ly = axis(-pad.leftThumbstick.yAxis.value)
        s.rx = axis(pad.rightThumbstick.xAxis.value)
        s.ry = axis(-pad.rightThumbstick.yAxis.value)
        return s
    }

    private static func axis(_ v: Float) -> Int16 {
        Int16(max(-32768, min(32767, v * 32767)))
    }
}

enum LightMode: String, Codable, CaseIterable, Identifiable {
    case console, custom, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .console: "Cor do jogo"
        case .custom: "Cor fixa"
        case .off: "Apagada"
        }
    }
}

/// One rumble motor driven continuously: a long haptic event whose intensity is changed live,
/// so updates at 100 Hz cost one parameter message instead of a new player each time.
private final class RumbleMotor {
    private let engine: CHHapticEngine
    private let sharpness: Float
    private var player: CHHapticAdvancedPatternPlayer?
    private var level: Float = 0
    private var running = false

    init(engine: CHHapticEngine, sharpness: Float) {
        self.engine = engine
        self.sharpness = sharpness
        engine.resetHandler = { [weak self] in
            self?.player = nil
            self?.running = false
        }
        engine.stoppedHandler = { [weak self] _ in
            self?.player = nil
            self?.running = false
        }
    }

    func set(_ value: Float) {
        let v = max(0, min(1, value))
        guard abs(v - level) > 0.01 else { return }
        level = v
        if v > 0, player == nil { startPlayer() }
        try? player?.sendParameters([CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: v, relativeTime: 0)],
                                    atTime: CHHapticTimeImmediate)
    }

    func stop() {
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
        level = 0
    }

    private func startPlayer() {
        if !running {
            try? engine.start()
            running = true
        }
        let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
        ], relativeTime: 0, duration: 30)
        guard let pattern = try? CHHapticPattern(events: [event], parameters: []),
              let p = try? engine.makeAdvancedPlayer(with: pattern) else { return }
        p.loopEnabled = true
        try? p.sendParameters([CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: 0, relativeTime: 0)],
                              atTime: CHHapticTimeImmediate)
        try? p.start(atTime: CHHapticTimeImmediate)
        player = p
    }
}
