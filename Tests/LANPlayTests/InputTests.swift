import CChiaki
import CoreMedia
import Foundation
import ImageIO
import Testing
@testable import LANPlay

@Suite struct HotkeyTests {
    @Test func psAloneIsATapOnRelease() {
        var f = HotkeyFilter()
        let down = f.filter([.ps], now: 0)
        #expect(down.pressed.isEmpty && !down.tapPS) // held back while we wait to see
        let up = f.filter([], now: 0.2)
        #expect(up.tapPS)
    }

    @Test func psPlusOptionsTogglesTheOverlayAndSendsNothing() {
        var f = HotkeyFilter()
        _ = f.filter([.ps], now: 0)
        let combo = f.filter([.ps, .options], now: 0.1)
        #expect(combo.action == .toggleOverlay)
        #expect(combo.pressed.isEmpty)
        let held = f.filter([.ps, .options], now: 0.2)
        #expect(held.action == nil) // fires once per press
        let up = f.filter([], now: 0.3)
        #expect(!up.tapPS) // the PS press was used by the shortcut
    }

    @Test func longPsPressReachesTheConsole() {
        var f = HotkeyFilter()
        _ = f.filter([.ps], now: 0)
        let long = f.filter([.ps], now: 0.9)
        #expect(long.pressed == [.ps])
        #expect(!f.filter([], now: 1.2).tapPS)
    }

    @Test func otherButtonsPassUntouched() {
        var f = HotkeyFilter()
        #expect(f.filter([.cross, .options], now: 0).pressed == [.cross, .options])
    }

    /// Holding a button for the game (✕ to run, L1 to aim) and tapping PS must still open the
    /// PS5's menu: only buttons pressed after PS make a shortcut.
    @Test func psTapWhileHoldingAComboButtonReachesTheConsole() {
        for held in [PSButton.cross, .l1, .r1, .square, .circle] {
            var f = HotkeyFilter()
            #expect(f.filter([held], now: 0).pressed == [held])
            let down = f.filter([held, .ps], now: 0.1)
            #expect(down.action == nil, "\(held)")
            #expect(down.pressed == [held]) // the game keeps the held button
            let up = f.filter([held], now: 0.25)
            #expect(up.tapPS, "\(held)")
            #expect(up.pressed == [held])
        }
    }

    @Test func longPsPressWhileHoldingAButtonReachesTheConsole() {
        var f = HotkeyFilter()
        _ = f.filter([.l1], now: 0)
        _ = f.filter([.l1, .ps], now: 0.1)
        let long = f.filter([.l1, .ps], now: 1.0)
        #expect(long.pressed == [.l1, .ps])
    }

    @Test func aButtonPressedAfterPsStillMakesTheShortcut() {
        var f = HotkeyFilter()
        _ = f.filter([.cross], now: 0)
        _ = f.filter([.cross, .ps], now: 0.1)
        #expect(f.filter([.cross, .ps, .r1], now: 0.2).action == .cycleInterpolation)
    }

    @Test func eachComboHasItsAction() {
        for (button, action) in HotkeyFilter.combos {
            var f = HotkeyFilter()
            _ = f.filter([.ps], now: 0)
            #expect(f.filter([.ps, button], now: 0.1).action == action)
        }
    }
}

@Suite struct DesktopInputTests {
    private func merge(keys: Set<UInt16> = [], shift: Bool = false, left: Bool = false, right: Bool = false,
                       stick: (Float, Float) = (0, 0), touch: (UInt16, UInt16)? = nil, pad: LPControllerState = LPControllerState()) -> LPControllerState {
        DesktopInput.merge(pad: pad, keys: keys, shift: shift, leftClick: left, rightClick: right,
                           mouseStick: (stick.0, stick.1), touch: touch.map { (x: $0.0, y: $0.1) }, touchClick: false)
    }

    @Test func wasdMovesTheLeftStickAndDiagonalsStayInRange() {
        let up = merge(keys: [13])
        #expect(up.ly == -32767 && up.lx == 0)
        let diag = merge(keys: [13, 2]) // W + D
        #expect(diag.lx > 23_000 && diag.lx < 23_200 && diag.ly < -23_000)
    }

    @Test func keysAndClicksBecomeButtonsAndTriggers() {
        let s = merge(keys: [49, 3], shift: true, left: true, right: true)
        #expect(s.buttons == PSButton.cross.bit | PSButton.triangle.bit | PSButton.l3.bit)
        #expect(s.r2 == 255 && s.l2 == 255)
    }

    @Test func gamepadAndKeyboardCombine() {
        var pad = LPControllerState()
        pad.buttons = PSButton.circle.bit
        pad.rx = 1000
        let s = merge(keys: [49], pad: pad)
        #expect(s.buttons == PSButton.circle.bit | PSButton.cross.bit)
        #expect(s.rx == 1000) // no mouse movement: the real stick wins
    }

    @Test func trackpadTouchFillsTheTouchpadWhenTheControllerIsNotTouched() {
        let s = merge(touch: (960, 470))
        #expect(s.touch_down && s.touch_x == 960 && s.touch_y == 470)
    }

    @Test func mouseMovementBecomesStickAndEasesBack() {
        let moving = DesktopInput.stickFromMouse(dx: 6, dy: -24, sensitivity: 1, previous: (0, 0))
        #expect(moving.x == 0.5 && moving.y == -1)
        let still = DesktopInput.stickFromMouse(dx: 0, dy: 0, sensitivity: 1, previous: moving)
        #expect(still.x == 0.25 && still.y == -0.5)
        let stopped = DesktopInput.stickFromMouse(dx: 0, dy: 0, sensitivity: 1, previous: (0.04, 0))
        #expect(stopped.x == 0)
    }
}

@Suite struct ScreenshotTests {
    private func frame(_ name: String) throws -> CVPixelBuffer {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)")
        let nals = AnnexB.split(try Data(contentsOf: url))
        let format = try #require(VideoPipeline.makeFormat(nals.filter { AnnexB.isParameterSet($0[0], hevc: true) }, hevc: true))
        let sample = try #require(VideoPipeline.makeSample(nals.filter { !AnnexB.isParameterSet($0[0], hevc: true) }, format: format))
        return try #require(try HardwareDecoder(format: format).decode(sample))
    }

    @Test func sdrAndHdrScreenshotsAreWrittenAtStreamSize() throws {
        let renderer = try MetalRenderer()
        renderer.upscaling = false
        for (fixture, hdr) in [("sdr.hevc", false), ("hdr10.hevc", true)] {
            let image = try #require(renderer.snapshot(try frame(fixture), hdr: hdr))
            #expect(image.width == 320 && image.height == 180)
            let url = try #require(Screenshot.save(image, hdr: hdr, game: "teste-lanplay"))
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(url.pathExtension == (hdr ? "heic" : "png"))
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(props[kCGImagePropertyPixelWidth] as? Int == 320)
            if hdr { #expect((props[kCGImagePropertyDepth] as? Int ?? 8) > 8) } // kept more than 8 bits
        }
    }
}

@Suite struct DeliberateMouseMoveTests {
    @Test func smallBumpsDoNotCount() {
        let g = DeliberateMouseMove()
        var fired = false
        for i in 0..<10 { fired = fired || g.add(dx: 2, dy: 1, at: Double(i) * 0.02) } // ~22 points in 0.2 s
        #expect(!fired)
    }

    @Test func aClearMovementCounts() {
        let g = DeliberateMouseMove()
        var fired = false
        for i in 0..<10 { fired = fired || g.add(dx: 8, dy: 0, at: Double(i) * 0.02) } // 80 points in 0.2 s
        #expect(fired)
    }

    @Test func slowDriftOverTimeDoesNotAddUp() {
        let g = DeliberateMouseMove()
        var fired = false
        for i in 0..<40 { fired = fired || g.add(dx: 3, dy: 0, at: Double(i) * 0.1) } // 120 points over 4 s
        #expect(!fired)
    }
}
