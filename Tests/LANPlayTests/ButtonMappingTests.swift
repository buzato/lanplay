import Foundation
import Testing
@testable import LANPlay

@Suite struct ButtonMappingTests {
    @Test func defaultPassesEverythingThrough() {
        let m = ButtonMapping()
        let r = m.apply(pressed: [.cross, .l1, .up, .ps], l2: 40, r2: 200)
        #expect(r.buttons == PSButton.cross.bit | PSButton.l1.bit | PSButton.up.bit | PSButton.ps.bit)
        #expect(r.l2 == 40 && r.r2 == 200) // analog values untouched
    }

    @Test func swapsTwoButtons() {
        var m = ButtonMapping()
        m.remap[.cross] = .circle
        m.remap[.circle] = .cross
        #expect(m.apply(pressed: [.cross], l2: 0, r2: 0).buttons == PSButton.circle.bit)
        #expect(m.apply(pressed: [.circle], l2: 0, r2: 0).buttons == PSButton.cross.bit)
    }

    @Test func triggerToButtonUsesHalfTravel() {
        var m = ButtonMapping()
        m.remap[.r2] = .r1
        #expect(m.apply(pressed: [], l2: 0, r2: 100).buttons == 0) // under half travel
        let pressed = m.apply(pressed: [], l2: 0, r2: 200)
        #expect(pressed.buttons == PSButton.r1.bit)
        #expect(pressed.r2 == 0) // R2 no longer reaches the console
    }

    @Test func buttonToTriggerPressesItFully() {
        var m = ButtonMapping()
        m.remap[.r1] = .r2
        let r = m.apply(pressed: [.r1], l2: 0, r2: 0)
        #expect(r.buttons == 0)
        #expect(r.r2 == 255)
    }

    @Test func disabledButtonSendsNothing() {
        var m = ButtonMapping()
        m.remap[.create] = PSButton.none
        #expect(m.apply(pressed: [.create], l2: 0, r2: 0).buttons == 0)
    }

    @Test func survivesSaving() throws {
        var m = ButtonMapping()
        m.remap[.square] = .triangle
        let back = try JSONDecoder().decode(ButtonMapping.self, from: JSONEncoder().encode(m))
        #expect(back == m)
    }
}
