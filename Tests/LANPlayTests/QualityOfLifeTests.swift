import Foundation
import Testing
@testable import LANPlay

@Suite struct QualityOfLifeTests {
    @Test func diagnosticsCSVHasOneRowPerSecondAndQuotesCommas() {
        var a = StreamStats()
        a.fps = 60; a.gameFps = 30; a.rttMs = 6.8; a.wifiRSSI = -48; a.wifiChannel = "5 (6 GHz)"
        a.renderPath = "MetalFX 1920→4112"; a.profile = "1920×1080 @ 60 · 50 Mbps"; a.dynamicRange = "HDR10 (PQ)"
        var b = a
        b.packetLossPct = 0.125
        b.wifiChannel = "36, 80 MHz" // a comma inside a value
        let csv = StreamSession.csv([(Date(timeIntervalSince1970: 0), a), (Date(timeIntervalSince1970: 1), b)])
        let lines = csv.split(separator: "\n")
        #expect(lines.count == 3) // header + 2 seconds
        #expect(lines[0].hasPrefix("hora,fps_stream,fps_jogo"))
        #expect(lines[1].contains(",60,30,"))
        #expect(lines[2].contains("0.125"))
        #expect(lines[2].contains("\"36, 80 MHz\""))
        let header = lines[0].split(separator: ",", omittingEmptySubsequences: false).count
        #expect(lines[1].split(separator: ",", omittingEmptySubsequences: false).count == header) // empty fields count too
    }

    /// Settings saved before the vertical sync option load with it off (the lower-latency default).
    @Test func vsyncDefaultsToOff() throws {
        let s = try JSONDecoder().decode(StreamSettings.self, from: Data("{}".utf8))
        #expect(s.vsync == false)
        #expect(StreamSettings().vsync == false)
    }

    @Test func consolesSavedBeforePerConsoleSettingsStillLoad() throws {
        let json = #"{"id":"6F2C2D8E-6F3A-4A2B-9C61-1F0F6F0A2B11","nickname":"PS5-126","host":"192.168.1.200","ps5":true,"registKey":"AAAAAAAAAAAAAAAAAAAAAA==","rpKey":"AAAAAAAAAAAAAAAAAAAAAA==","mac":"AAAAAAAA","accountID":"AAAAAAAAAAA="}"#
        let console = try JSONDecoder().decode(Console.self, from: Data(json.utf8))
        #expect(console.settings == nil)
        #expect(console.nickname == "PS5-126")
    }

    @Test func perConsoleSettingsRoundTrip() throws {
        var settings = StreamSettings()
        settings.bitrateKbps = 15_000
        settings.mapping.remap[.cross] = .circle
        let console = Console(nickname: "PS4 da sala", host: "192.168.1.50", ps5: false, registKey: Data(count: 16),
                              rpKey: Data(count: 16), mac: Data(count: 6), accountID: Data(count: 8), settings: settings)
        let back = try JSONDecoder().decode(Console.self, from: JSONEncoder().encode(console))
        #expect(back.settings == settings)
        #expect(!back.ps5)
    }
}
