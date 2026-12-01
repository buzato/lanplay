import Darwin
import Foundation

/// Shows "Playing …" on Discord while a session runs, through the Discord app's local IPC socket.
///
/// Discord shows the name of a Discord application, so it needs an Application ID: create one at
/// discord.com/developers/applications (named e.g. "PlayStation 5") and paste its ID in the settings.
/// The game itself (from the LAN search) goes in the details line.
final class DiscordPresence: @unchecked Sendable {
    private var fd: Int32 = -1
    private let queue = DispatchQueue(label: "lanplay.discord")
    private let appID: String

    init(appID: String) { self.appID = appID.trimmingCharacters(in: .whitespaces) }

    deinit { if fd >= 0 { close(fd) } }

    /// Sets the activity (or clears it with nil). Does nothing when Discord is not running.
    func update(details: String?, state: String?, since: Date?) {
        let id = appID
        guard !id.isEmpty else { return }
        queue.async { [self] in
            if fd < 0 { connect(appID: id) }
            guard fd >= 0 else { return }
            var args: [String: Any] = ["pid": Int(getpid())]
            if details != nil || state != nil {
                var activity: [String: Any] = [:]
                if let details { activity["details"] = details }
                if let state { activity["state"] = state }
                if let since { activity["timestamps"] = ["start": Int(since.timeIntervalSince1970)] }
                args["activity"] = activity
            }
            let payload: [String: Any] = ["cmd": "SET_ACTIVITY", "args": args, "nonce": UUID().uuidString]
            if !send(op: 1, payload) { close(fd); fd = -1 }
        }
    }

    func clear() { update(details: nil, state: nil, since: nil) }

    // MARK: IPC

    /// Discord listens on $TMPDIR/discord-ipc-0 … 9.
    private func connect(appID: String) {
        let dir = NSTemporaryDirectory()
        for i in 0..<10 {
            let path = (dir as NSString).appendingPathComponent("discord-ipc-\(i)")
            let s = socket(AF_UNIX, SOCK_STREAM, 0)
            guard s >= 0 else { return }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            _ = withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                path.utf8CString.withUnsafeBytes { raw.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(raw.count - 1))) }
            }
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            if ok == 0 {
                fd = s
                var timeout = timeval(tv_sec: 2, tv_usec: 0)
                setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                if send(op: 0, ["v": 1, "client_id": appID]), readFrame() != nil { return }
                close(s); fd = -1
                return
            }
            close(s)
        }
    }

    /// Frame: op (UInt32 LE), length (UInt32 LE), JSON.
    static func frame(op: UInt32, _ json: [String: Any]) -> Data? {
        guard let body = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        var d = Data()
        withUnsafeBytes(of: op.littleEndian) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(body.count).littleEndian) { d.append(contentsOf: $0) }
        d.append(body)
        return d
    }

    private func send(op: UInt32, _ json: [String: Any]) -> Bool {
        guard let d = Self.frame(op: op, json) else { return false }
        return d.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, d.count) } == d.count
    }

    private func readFrame() -> Data? {
        var header = [UInt8](repeating: 0, count: 8)
        guard recv(fd, &header, 8, MSG_WAITALL) == 8 else { return nil }
        let length = Int(UInt32(header[4]) | UInt32(header[5]) << 8 | UInt32(header[6]) << 16 | UInt32(header[7]) << 24)
        var body = [UInt8](repeating: 0, count: min(length, 65536))
        guard recv(fd, &body, body.count, MSG_WAITALL) == body.count else { return nil }
        return Data(body)
    }
}
