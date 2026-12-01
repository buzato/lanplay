import Foundation
import Testing
@testable import LANPlay

@Suite struct QuickWinsTests {
    // 1920×1080 on a 16:10 MacBook screen (3456×2160 pixels).
    @Test func fitLeavesBarsZoomCropsStretchFills() {
        let src = (1920, 1080), dst = (3456, 2160)
        let fit = MetalRenderer.place(source: src, target: dst, scaling: .fit)
        #expect(fit.width == 3456 && fit.height == 1944 && fit.x == 0 && fit.y == 108)

        let zoom = MetalRenderer.place(source: src, target: dst, scaling: .zoom)
        #expect(zoom.height == 2160 && zoom.width == 3840)
        #expect(zoom.x == -192 && zoom.y == 0) // 192 px cut off each side

        let stretch = MetalRenderer.place(source: src, target: dst, scaling: .stretch)
        #expect(stretch.x == 0 && stretch.y == 0 && stretch.width == 3456 && stretch.height == 2160)

        // A 16:9 screen looks the same in every mode.
        for mode in VideoScaling.allCases {
            let r = MetalRenderer.place(source: src, target: (3840, 2160), scaling: mode)
            #expect(r.x == 0 && r.y == 0 && r.width == 3840 && r.height == 2160)
        }
    }

    @Test func scalingCyclesThroughEveryMode() {
        #expect(VideoScaling.fit.next == .zoom)
        #expect(VideoScaling.zoom.next == .stretch)
        #expect(VideoScaling.stretch.next == .fit)
    }

    @Test func settingsSavedBeforeTheseOptionsDefaultToOff() throws {
        let s = try JSONDecoder().decode(StreamSettings.self, from: Data(#"{"fps":60}"#.utf8))
        #expect(s.scaling == .fit)
        #expect(!s.disableAWDL)
    }

    @Test func batteryLabelAndLowWarning() {
        #expect(Gamepad.Battery(level: 0.8, charging: false, full: false).label == "80 %")
        #expect(Gamepad.Battery(level: 0.4, charging: true, full: false).label == "40 % ⚡")
        #expect(Gamepad.Battery(level: 1, charging: false, full: true).label == "cheia")
        #expect(Gamepad.Battery(level: 0.1, charging: false, full: false).low)
        #expect(!Gamepad.Battery(level: 0.1, charging: true, full: false).low) // on the cable
        #expect(!Gamepad.Battery(level: 0.5, charging: false, full: false).low)
    }

    /// The AppleScript literal must hand the shell exactly the loop we built.
    @Test func appleScriptQuotingRoundTrips() throws {
        let loop = AWDLGuard.shellLoop(pid: 4242, flag: "/Users/a b/it's here/awdl-off")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "return " + AWDLGuard.appleScriptString(loop)]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(text.trimmingCharacters(in: .newlines) == loop)
    }

    /// Runs the real loop with a fake ifconfig that logs its arguments: down while the flag
    /// exists, up when it goes away, and up again when the app's process ends.
    @Test(.timeLimit(.minutes(1))) func watcherFollowsTheFlagAndTheAppProcess() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("awdl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("log"), fake = dir.appendingPathComponent("ifconfig")
        let flag = dir.appendingPathComponent("awdl-off")
        try "#!/bin/sh\necho \"$2\" >> '\(log.path)'\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        // Stands in for LANPlay: the loop lives as long as this process.
        let app = Process()
        app.executableURL = URL(fileURLWithPath: "/bin/sleep")
        app.arguments = ["30"]
        try app.run()

        FileManager.default.createFile(atPath: flag.path, contents: nil)
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", AWDLGuard.shellLoop(pid: app.processIdentifier, flag: flag.path, ifconfig: fake.path)]
        try sh.run()
        sh.waitUntilExit() // returns at once: the loop runs in the background

        func lines() -> [String] {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        func wait(until ok: ([String]) -> Bool) async throws {
            for _ in 0..<40 where !ok(lines()) { try await Task.sleep(for: .milliseconds(100)) }
        }

        try await wait { $0.contains("down") }
        #expect(lines().first == "down")
        try FileManager.default.removeItem(at: flag)
        try await wait { $0.last == "up" }
        #expect(lines().last == "up")

        FileManager.default.createFile(atPath: flag.path, contents: nil)
        try await wait { $0.last == "down" }
        app.terminate()
        try await wait { $0.last == "up" }
        #expect(lines().last == "up") // the app went away with the flag still there
        let count = lines().count
        try await Task.sleep(for: .milliseconds(1500))
        #expect(lines().count == count) // and the loop has exited
    }
}
