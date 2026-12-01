import Foundation
import Testing
@testable import LANPlay

@Suite struct AnnexBTests {
    @Test func splitsThreeAndFourByteStartCodes() {
        let data = Data([0, 0, 0, 1, 0x40, 0x01, 0xAA,   // HEVC VPS
                         0, 0, 1, 0x42, 0x01, 0xBB,      // HEVC SPS
                         0, 0, 0, 1, 0x26, 0x01, 0xCC, 0xDD]) // IDR slice
        let nals = AnnexB.split(data)
        #expect(nals == [Data([0x40, 0x01, 0xAA]), Data([0x42, 0x01, 0xBB]), Data([0x26, 0x01, 0xCC, 0xDD])])
    }

    @Test func detectsParameterSets() {
        #expect(AnnexB.isParameterSet(0x40, hevc: true))   // VPS
        #expect(AnnexB.isParameterSet(0x42, hevc: true))   // SPS
        #expect(AnnexB.isParameterSet(0x44, hevc: true))   // PPS
        #expect(!AnnexB.isParameterSet(0x26, hevc: true))  // IDR
        #expect(AnnexB.isParameterSet(0x67, hevc: false))  // H.264 SPS
        #expect(AnnexB.isParameterSet(0x68, hevc: false))  // H.264 PPS
        #expect(!AnnexB.isParameterSet(0x65, hevc: false)) // H.264 IDR
    }

    @Test func emptyInput() {
        #expect(AnnexB.split(Data()).isEmpty)
        #expect(AnnexB.split(Data([0, 0])).isEmpty)
    }
}
