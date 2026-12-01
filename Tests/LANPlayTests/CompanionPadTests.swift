import CChiaki
import Foundation
import Testing
@testable import LANPlay

struct CompanionPadTests {
    @Test func frameRoundTrip() {
        let state = CompanionPad.State(buttons: PSButton.ps.bit | PSButton.cross.bit, touch: (1200, 300),
                                       gyro: SIMD3(0.1, -2, 3.5), accel: SIMD3(0, 1, -0.25))
        let data = CompanionPad.Frame(state: state).data
        #expect(data.count == CompanionPad.frameSize)
        #expect(data.prefix(3) == Data([0x4C, 0x50, 4]))
        #expect(CompanionPad.Frame(data)?.state == state)
    }

    @Test func helloAndGarbage() {
        #expect(CompanionPad.Frame(CompanionPad.Frame.hello(code: 4821).data)?.word == 4821)
        #expect(CompanionPad.Frame(Data(repeating: 0, count: 40)) == nil)
        #expect(CompanionPad.Frame(Data([0x4C, 0x50, 4])) == nil)
    }

    @Test func noTouchNoMotion() {
        let s = CompanionPad.Frame(CompanionPad.Frame(state: .init(buttons: 3)).data)!.state
        #expect(s.touch == nil && s.gyro == nil && s.accel == nil && s.buttons == 3)
    }

    @Test func mergeAddsButtonsTouchAndMotion() {
        var pad = LPControllerState()
        pad.buttons = PSButton.circle.bit
        pad.gyro_x = 9
        let c = CompanionPad.State(buttons: PSButton.touchpad.bit, touch: (10, 20), gyro: SIMD3(1, 2, 3), accel: SIMD3(0, 1, 0))
        let s = DesktopInput.merge(pad: pad, keys: [], shift: false, leftClick: false, rightClick: false,
                                   mouseStick: (0, 0), touch: nil, touchClick: false, companion: c)
        #expect(s.buttons == PSButton.circle.bit | PSButton.touchpad.bit)
        #expect(s.touch_down && s.touch_x == 10 && s.touch_y == 20)
        #expect(s.gyro_x == 1 && s.gyro_y == 2 && s.gyro_z == 3 && s.accel_y == 1)
    }

    @Test func mergeKeepsControllerMotionWithoutPhoneGyro() {
        var pad = LPControllerState()
        pad.gyro_y = 4
        let s = DesktopInput.merge(pad: pad, keys: [], shift: false, leftClick: false, rightClick: false,
                                   mouseStick: (0, 0), touch: nil, touchClick: false, companion: .init(buttons: 0))
        #expect(s.gyro_y == 4)
    }

    /// Lying flat, screen up: gravity points down out of the back, so the controller feels +1 g up.
    @Test func motionAxes() {
        let flat = CompanionPad.controllerMotion(rotation: SIMD3(0, 0, 0.5), gravity: SIMD3(0, 0, -1), user: .zero, homeRight: true)
        #expect(flat.accel == SIMD3(0, 1, 0))
        #expect(flat.gyro == SIMD3(0, 0.5, 0)) // turning on the table is yaw
        // Tilting the far edge up (phone x points away from the player when home is on the right) is pitch.
        let pitch = CompanionPad.controllerMotion(rotation: SIMD3(0, -1, 0), gravity: SIMD3(0, 0, -1), user: .zero, homeRight: true)
        #expect(pitch.gyro.x == 1)
        let other = CompanionPad.controllerMotion(rotation: SIMD3(0, -1, 0), gravity: SIMD3(0, 0, -1), user: .zero, homeRight: false)
        #expect(other.gyro.x == -1)
    }

    @Test func codeIsStable() {
        let d = UserDefaults(suiteName: "pad-test-\(UUID())")!
        let a = CompanionPad.storedCode(d)
        #expect((1000...9999).contains(a) && CompanionPad.storedCode(d) == a)
    }
}
