#if os(macOS)
import CoreWLAN
#endif
import Darwin
import Foundation

/// Measures the path to the console before playing: round trip, its variation (jitter) and loss,
/// with ping (ICMP echo, which macOS allows without admin rights). The console's search service
/// is no good for this: it answers late and skips replies, so it measures the console, not the network.
/// The Wi-Fi link speed is read from the Mac. From that it recommends bitrate, frame pacing
/// and audio buffer.
enum NetworkTest {
    struct Result: Equatable {
        var rttMs: Double          // median
        var jitterMs: Double       // mean deviation between consecutive round trips
        var lossPct: Double
        var linkMbps: Double?      // Wi-Fi transmit rate; nil on a cable
        var band: String?
        var recommendation: Recommendation
    }

    struct Recommendation: Equatable {
        var bitrateKbps: Int
        var pacing: FramePacing
        var audioBufferMs: Int
        var notes: [String]
    }

    /// Sends `count` probes 20 ms apart and waits up to 300 ms for each answer. Blocking: call off
    /// the main thread. Nil when the console cannot be reached at all.
    static func run(host: String, ps5: Bool, count: Int = 60) -> Result? {
        var rtts = ping(host: host, count: count)
        if rtts.isEmpty || rtts.allSatisfy({ $0 == nil }) {
            // No ICMP (blocked somewhere): fall back to the search packet, which overstates latency.
            rtts = probe(host: host, port: ps5 ? 9302 : 987, version: ps5 ? "00030010" : "00020020", count: count)
        }
        var link: Double?, band: String?
        #if os(macOS)
        if let wifi = CWWiFiClient.shared().interface(), wifi.powerOn(), wifi.ssid() != nil || wifi.rssiValue() != 0 {
            link = wifi.transmitRate()
            band = switch wifi.wlanChannel()?.channelBand {
            case .band2GHz?: "2,4 GHz"
            case .band5GHz?: "5 GHz"
            case .band6GHz?: "6 GHz"
            default: nil
            }
        }
        #endif
        return analyse(rtts: rtts, linkMbps: link, band: band)
    }

    /// ICMP echo over a datagram socket (no root needed on macOS). Nil entries are lost pings.
    static func ping(host: String, count: Int) -> [Double?] {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_DGRAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &info) == 0, let info else { return [] }
        defer { freeaddrinfo(info) }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        guard connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 else { return [] }
        let ident = UInt16(truncatingIfNeeded: getpid())
        var buffer = [UInt8](repeating: 0, count: 2048)
        var out: [Double?] = []
        for seq in 0..<count {
            while recv(fd, &buffer, buffer.count, MSG_DONTWAIT) > 0 {}
            let packet = echoRequest(id: ident, seq: UInt16(seq))
            let start = DispatchTime.now().uptimeNanoseconds
            guard send(fd, packet, packet.count, 0) == packet.count else { out.append(nil); continue }
            var answered: Double?
            let deadline = start + 300_000_000
            while answered == nil {
                let now = DispatchTime.now().uptimeNanoseconds
                guard now < deadline else { break }
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&pfd, 1, Int32((deadline - now) / 1_000_000) + 1) > 0 else { break }
                let n = recv(fd, &buffer, buffer.count, 0)
                guard n > 0 else { break }
                // Darwin hands back the IP header too; skip it when present.
                let offset = (buffer[0] >> 4) == 4 ? Int(buffer[0] & 0x0F) * 4 : 0
                guard n >= offset + 8, buffer[offset] == 0 else { continue } // 0 = echo reply
                let replySeq = UInt16(buffer[offset + 6]) << 8 | UInt16(buffer[offset + 7])
                if replySeq == UInt16(seq) {
                    answered = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                }
            }
            out.append(answered)
            usleep(20_000)
        }
        return out
    }

    /// ICMP echo request: type 8, code 0, checksum, id, sequence, 16 bytes of payload.
    static func echoRequest(id: UInt16, seq: UInt16) -> [UInt8] {
        var p: [UInt8] = [8, 0, 0, 0, UInt8(id >> 8), UInt8(id & 0xFF), UInt8(seq >> 8), UInt8(seq & 0xFF)]
        p += Array("LANPlay rede ok!".utf8)
        var sum: UInt32 = 0
        for i in stride(from: 0, to: p.count, by: 2) {
            sum += UInt32(p[i]) << 8 | UInt32(i + 1 < p.count ? p[i + 1] : 0)
        }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        let check = ~UInt16(sum)
        p[2] = UInt8(check >> 8)
        p[3] = UInt8(check & 0xFF)
        return p
    }

    static func probe(host: String, port: UInt16, version: String, count: Int) -> [Double?] {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_DGRAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &info) == 0, let info else { return [] }
        defer { freeaddrinfo(info) }
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        guard connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 else { return [] }
        let packet = Array("SRCH * HTTP/1.1\ndevice-discovery-protocol-version:\(version)\n".utf8)
        var buffer = [UInt8](repeating: 0, count: 2048)
        var out: [Double?] = []
        for _ in 0..<count {
            // Drop late answers to earlier probes so they are not taken for this one.
            while recv(fd, &buffer, buffer.count, MSG_DONTWAIT) > 0 {}
            let start = DispatchTime.now().uptimeNanoseconds
            guard send(fd, packet, packet.count, 0) == packet.count else { out.append(nil); continue }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&pfd, 1, 300) > 0, recv(fd, &buffer, buffer.count, 0) > 0 {
                out.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            } else {
                out.append(nil)
            }
            usleep(20_000)
        }
        return out
    }

    static func analyse(rtts: [Double?], linkMbps: Double?, band: String?) -> Result? {
        let got = rtts.compactMap { $0 }
        guard !got.isEmpty else { return nil }
        let sorted = got.sorted()
        let median = sorted[sorted.count / 2]
        let jitter = got.count > 1 ? zip(got, got.dropFirst()).map { abs($0 - $1) }.reduce(0, +) / Double(got.count - 1) : 0
        let loss = Double(rtts.count - got.count) / Double(max(rtts.count, 1)) * 100
        return Result(rttMs: median, jitterMs: jitter, lossPct: loss, linkMbps: linkMbps, band: band,
                      recommendation: recommend(rttMs: median, jitterMs: jitter, lossPct: loss, linkMbps: linkMbps, band: band))
    }

    static func recommend(rttMs: Double, jitterMs: Double, lossPct: Double, linkMbps: Double?, band: String?) -> Recommendation {
        var notes: [String] = []
        // Real Wi-Fi throughput is about half the link rate, and the stream should use at most
        // a fraction of that to leave room for retries.
        var bitrate: Int
        if let link = linkMbps {
            bitrate = switch link {
            case 600...: 50_000
            case 400..<600: 40_000
            case 250..<400: 30_000
            case 120..<250: 20_000
            default: 10_000
            }
            if link < 250 { notes.append("Velocidade do Wi-Fi baixa (\(Int(link)) Mbps): aproxime o Mac do roteador.") }
        } else {
            bitrate = 50_000 // cable
        }
        if band == "2,4 GHz" {
            bitrate = min(bitrate, 15_000)
            notes.append("O Mac está em 2,4 GHz: a rede de 5 ou 6 GHz é bem melhor para jogar.")
        }
        if lossPct >= 3 {
            bitrate = max(10_000, bitrate / 2)
            notes.append(String(format: "Perda de %.0f %%: bitrate reduzido pela metade.", lossPct))
        } else if lossPct >= 1 {
            bitrate = max(10_000, bitrate * 3 / 4)
            notes.append(String(format: "Perda de %.1f %%: bitrate um pouco menor.", lossPct))
        }
        let unsteady = jitterMs >= 3
        if unsteady { notes.append(String(format: "Variação de %.1f ms: o ritmo suave esconde os trancos.", jitterMs)) }
        if rttMs >= 20 { notes.append(String(format: "Latência de %.0f ms: alta para uma rede de casa.", rttMs)) }
        if notes.isEmpty { notes.append("Rede boa para jogar.") }
        let audio = jitterMs >= 8 || lossPct >= 3 ? 60 : jitterMs >= 3 ? 30 : 20
        return Recommendation(bitrateKbps: bitrate, pacing: unsteady ? .smooth : .immediate, audioBufferMs: audio, notes: notes)
    }
}
