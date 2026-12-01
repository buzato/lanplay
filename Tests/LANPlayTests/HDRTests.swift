import Foundation
import Testing
@testable import LANPlay

/// Fixtures: one 320×180 frame each, made with
/// `ffmpeg -f lavfi -i testsrc2 -pix_fmt yuv420p10le -c:v libx265 -x265-params colorprim=bt2020:transfer=smpte2084:...`
/// (and the BT.709 equivalent for SDR).
@Suite struct HDRTests {
    private func parameterSets(_ name: String) throws -> [Data] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).hevc")
        let nals = AnnexB.split(try Data(contentsOf: url))
        return nals.filter { AnnexB.isParameterSet($0[0], hevc: true) }
    }

    @Test func recognisesHDR10Stream() throws {
        let sets = try parameterSets("hdr10")
        #expect(sets.count == 3) // VPS, SPS, PPS
        let format = try #require(VideoPipeline.makeFormat(sets, hevc: true))
        #expect(VideoPipeline.dynamicRange(of: format) == "HDR10 (PQ)")
    }

    @Test func recognisesSDRStream() throws {
        let format = try #require(VideoPipeline.makeFormat(try parameterSets("sdr"), hevc: true))
        #expect(VideoPipeline.dynamicRange(of: format) == "SDR")
    }

    @Test func savedFourKResolutionLoadsAs1080p() throws {
        let json = #"{"resolution":6,"fps":60,"bitrateKbps":60000,"hevc":true}"#
        let s = try JSONDecoder().decode(StreamSettings.self, from: Data(json.utf8))
        #expect(s.resolution == .p1080)
    }

    @Test func oldSettingsWithoutHDRKeyStillLoad() throws {
        let json = #"{"resolution":4,"fps":60,"bitrateKbps":15000,"hevc":true,"showOverlay":false}"#
        let s = try JSONDecoder().decode(StreamSettings.self, from: Data(json.utf8))
        #expect(s.bitrateKbps == 15000)
        #expect(s.hdr)
        #expect(!s.showOverlay)
    }
}
