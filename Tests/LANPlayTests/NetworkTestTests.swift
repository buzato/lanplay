import Foundation
import Testing
@testable import LANPlay

@Suite struct NetworkTestTests {
    @Test func goodHomeNetworkGetsFullBitrateAndImmediatePacing() {
        let r = NetworkTest.recommend(rttMs: 5, jitterMs: 1, lossPct: 0, linkMbps: 1200, band: "6 GHz")
        #expect(r.bitrateKbps == 50_000 && r.pacing == .immediate && r.audioBufferMs == 20)
        #expect(r.notes == ["Rede boa para jogar."])
    }

    @Test func weakWifiWithLossAndJitterGetsLessAndSmooth() {
        let r = NetworkTest.recommend(rttMs: 12, jitterMs: 5, lossPct: 4, linkMbps: 300, band: "5 GHz")
        #expect(r.bitrateKbps == 15_000) // 30 Mbps for the link, halved for the loss
        #expect(r.pacing == .smooth && r.audioBufferMs == 60) // 4 % loss: the larger buffer
    }

    @Test func twoPointFourGigahertzIsCapped() {
        let r = NetworkTest.recommend(rttMs: 6, jitterMs: 1, lossPct: 0, linkMbps: 700, band: "2,4 GHz")
        #expect(r.bitrateKbps == 15_000)
        #expect(r.notes.contains { $0.contains("2,4 GHz") })
    }

    @Test func analyseCountsLossAndJitter() throws {
        let r = try #require(NetworkTest.analyse(rtts: [4, 6, nil, 4, 6], linkMbps: nil, band: nil))
        #expect(r.lossPct == 20)
        #expect(r.rttMs == 6 || r.rttMs == 4)
        #expect(abs(r.jitterMs - 2) < 0.001)
        #expect(NetworkTest.analyse(rtts: [nil, nil], linkMbps: nil, band: nil) == nil)
    }

    /// Against a real console: LANPLAY_CONSOLE=192.168.1.200 swift test --filter realConsole
    @Test func realConsole() throws {
        guard let host = ProcessInfo.processInfo.environment["LANPLAY_CONSOLE"] else { return }
        let r = try #require(NetworkTest.run(host: host, ps5: true, count: 40))
        print("REDE rtt \(r.rttMs) ms · jitter \(r.jitterMs) ms · perda \(r.lossPct) % · link \(r.linkMbps ?? 0) · \(r.band ?? "cabo") → \(r.recommendation)")
    }
}

@Suite struct AccountTests {
    @Test func npssoIsReadFromTheValueOrTheWholeLine() {
        #expect(PSNAccount.npssoValue("AbC123") == "AbC123")
        #expect(PSNAccount.npssoValue("  {\"npsso\":\"AbC123\"}\n") == "AbC123")
        #expect(PSNAccount.npssoValue("\"AbC123\"") == "AbC123")
        #expect(PSNAccount.npssoValue("") == nil)
        #expect(PSNAccount.npssoValue("{\"error\":\"x\"}") == nil)
    }

    @Test func sessionsWithoutVideoTellLibchiakiWhatToDrop() {
        #expect(StreamSession.Kind.full.disableAV == 0)
        #expect(StreamSession.Kind.voiceOnly.disableAV == 2)        // audio stays for the chat
        #expect(StreamSession.Kind.controllerOnly.disableAV == 3)   // neither
    }
}
