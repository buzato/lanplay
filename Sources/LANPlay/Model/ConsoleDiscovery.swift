import Foundation
import CChiaki

/// A console answering the LAN search.
struct FoundConsole: Identifiable, Equatable {
    enum State: Equatable { case on, standby, unknown }
    var id: String          // MAC address as hex, stable across IP changes
    var address: String
    var name: String
    var state: State
    var ps5: Bool
    var runningApp: String
    var runningTitleID: String = ""
    var systemVersion: String = ""

    /// "14230000" → "14.23"; empty when unknown.
    static func readableVersion(_ raw: String) -> String {
        guard raw.count >= 4, raw.allSatisfy(\.isNumber) else { return raw }
        let digits = Array(raw)
        let major = Int(String(digits[0..<2])) ?? 0
        return "\(major).\(String(digits[2..<4]))"
    }
}

private final class DiscoverySink: @unchecked Sendable {
    var onHosts: (([FoundConsole]) -> Void)?
}

/// Reads a fixed-size C char array (imported as a tuple) as a String.
private func fixedString<T>(_ field: inout T) -> String {
    withUnsafeBytes(of: &field) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
}

private let discoveryCallback: LPDiscoveryCb = { ctx, hosts, count in
    guard let ctx else { return }
    var found: [FoundConsole] = []
    for i in 0..<count {
        guard var h = hosts?[i] else { continue }
        found.append(FoundConsole(
            id: fixedString(&h.host_id).uppercased(),
            address: fixedString(&h.host_addr),
            name: fixedString(&h.host_name),
            state: h.state == Int32(LP_HOST_READY.rawValue) ? .on : h.state == Int32(LP_HOST_STANDBY.rawValue) ? .standby : .unknown,
            ps5: h.ps5,
            runningApp: fixedString(&h.running_app),
            runningTitleID: fixedString(&h.running_titleid),
            systemVersion: fixedString(&h.system_version)))
    }
    Unmanaged<DiscoverySink>.fromOpaque(ctx).takeUnretainedValue().onHosts?(found)
}

/// Keeps a live list of the consoles on the network (search every 500 ms).
@MainActor
final class ConsoleDiscovery: ObservableObject {
    @Published private(set) var consoles: [FoundConsole] = []
    private var handle: OpaquePointer?
    private var ctx: UnsafeMutableRawPointer?

    func start() {
        guard handle == nil else { return }
        let sink = DiscoverySink()
        sink.onHosts = { [weak self] found in
            DispatchQueue.main.async { self?.consoles = found.sorted { $0.name < $1.name } }
        }
        let ctx = Unmanaged.passRetained(sink).toOpaque()
        guard let h = lp_discovery_start(discoveryCallback, ctx) else {
            Unmanaged<DiscoverySink>.fromOpaque(ctx).release()
            return
        }
        handle = h
        self.ctx = ctx
    }

    /// Stops searching (during a session, to keep the network quiet).
    func stop() {
        guard let h = handle, let c = ctx else { return }
        handle = nil
        ctx = nil
        consoles = []
        DispatchQueue.global().async {
            lp_discovery_free(h)
            Unmanaged<DiscoverySink>.fromOpaque(c).release()
        }
    }

    /// The live entry for a paired console: by MAC first, so a new IP from DHCP is still found.
    func match(_ console: Console) -> FoundConsole? { Self.match(console, in: consoles) }

    nonisolated static func match(_ console: Console, in found: [FoundConsole]) -> FoundConsole? {
        let mac = console.mac.map { String(format: "%02X", $0) }.joined()
        if !mac.isEmpty, mac != "000000000000", let byMac = found.first(where: { $0.id == mac }) { return byMac }
        return found.first { $0.address == console.host }
    }

    /// Consoles on the network that are not paired yet.
    func unpaired(_ paired: [Console]) -> [FoundConsole] {
        consoles.filter { found in !paired.contains { match($0)?.id == found.id } }
    }
}

extension Console {
    /// Sends the wake-up packet. Returns false when it could not be sent.
    func sendWakeup() -> Bool {
        host.withCString { host in
            registKey.withUnsafeBytes { key in
                lp_wakeup(host, key.bindMemory(to: CChar.self).baseAddress!, ps5) == 0
            }
        }
    }
}
