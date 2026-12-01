import Darwin
import Foundation

/// Asks one console directly (unicast) whether it is on or resting, with the same search packet
/// the LAN search broadcasts. iPhone and iPad apps need a special Apple entitlement to broadcast,
/// so the mobile app checks each paired console by its address instead.
enum ConsoleProbe {
    /// Blocking (up to `timeout` ms): call off the main thread. Nil when the console did not answer.
    static func state(host: String, ps5: Bool, timeout: Int32 = 400) -> FoundConsole.State? {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_DGRAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, ps5 ? "9302" : "987", &hints, &info) == 0, let info else { return nil }
        defer { freeaddrinfo(info) }
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 else { return nil }
        let packet = Array("SRCH * HTTP/1.1\ndevice-discovery-protocol-version:\(ps5 ? "00030010" : "00020020")\n".utf8)
        guard send(fd, packet, packet.count, 0) == packet.count else { return nil }
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var buffer = [UInt8](repeating: 0, count: 2048)
        guard poll(&pfd, 1, timeout) > 0 else { return nil }
        let n = recv(fd, &buffer, buffer.count, 0)
        guard n > 0 else { return nil }
        return parse(String(decoding: buffer.prefix(n), as: UTF8.self))
    }

    /// "HTTP/1.1 200 Ok" = on, "HTTP/1.1 620 Server Standby" = resting.
    static func parse(_ reply: String) -> FoundConsole.State {
        let first = reply.split(separator: "\n").first.map(String.init) ?? ""
        if first.contains(" 200") { return .on }
        if first.contains(" 620") { return .standby }
        return .unknown
    }
}
