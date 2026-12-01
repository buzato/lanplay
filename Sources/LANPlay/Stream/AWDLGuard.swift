import Foundation

/// Keeps AWDL (the radio behind AirDrop, Handoff, Sidecar and Universal Control) off while a
/// game runs. AWDL makes the Wi-Fi card hop to another channel several times a second, which
/// shows up as bursts of lost video packets.
///
/// Turning it off needs root, so the first time per launch macOS asks for the admin password
/// and starts a small root loop. The loop does not trust anything but a flag file and LANPlay's
/// process id: while the flag exists it keeps awdl0 down (macOS brings it back up on its own),
/// when the flag goes away it brings awdl0 back, and when LANPlay quits or crashes it brings
/// awdl0 back and exits.
@MainActor
final class AWDLGuard {
    static let shared = AWDLGuard()

    enum Failure: LocalizedError {
        case cancelled, failed(String)
        var errorDescription: String? {
            switch self {
            case .cancelled: "AWDL continua ligado: a senha de administrador foi cancelada."
            case .failed(let why): "Não foi possível desligar o AWDL: \(why)"
            }
        }
    }

    private var watcherRunning = false
    private var asking = false

    nonisolated static let flag: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dev.buzato.lanplay", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("awdl-off")
    }()

    /// Turns AWDL off for the session. Calls back with an error the user should see, if any.
    func engage(onError: @escaping @MainActor @Sendable (Error) -> Void) {
        FileManager.default.createFile(atPath: Self.flag.path, contents: nil)
        guard !watcherRunning, !asking else { return }
        asking = true
        let script = Self.appleScript(pid: ProcessInfo.processInfo.processIdentifier, flag: Self.flag.path)
        Task.detached {
            let result = Self.run(script)
            await MainActor.run {
                self.asking = false
                switch result {
                case .success: self.watcherRunning = true
                case .failure(let error):
                    try? FileManager.default.removeItem(at: Self.flag)
                    onError(error)
                }
            }
        }
    }

    /// Lets AWDL come back (within a second, if the root loop is running).
    func release() {
        try? FileManager.default.removeItem(at: Self.flag)
    }

    /// The root loop as one shell command, run in the background so the prompt returns at once.
    /// `ifconfig` is only swapped out by the tests, which cannot run as root.
    nonisolated static func shellLoop(pid: Int32, flag: String, ifconfig: String = "/sbin/ifconfig") -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let ifc = q(ifconfig)
        return "( D=0; while /bin/kill -0 \(pid) 2>/dev/null; do "
            + "if [ -f \(q(flag)) ]; then \(ifc) awdl0 down; D=1; "
            + "elif [ \"$D\" = 1 ]; then \(ifc) awdl0 up; D=0; fi; /bin/sleep 1; done; "
            + "[ \"$D\" = 1 ] && \(ifc) awdl0 up ) >/dev/null 2>&1 &"
    }

    /// A string as an AppleScript literal.
    nonisolated static func appleScriptString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    nonisolated static func appleScript(pid: Int32, flag: String) -> String {
        "do shell script \(appleScriptString(shellLoop(pid: pid, flag: flag))) with prompt \"O LANPlay quer desligar o AWDL (AirDrop e Handoff) enquanto você joga, para o Wi-Fi não trocar de canal.\" with administrator privileges"
    }

    private nonisolated static func run(_ script: String) -> Result<Void, Error> {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { return .failure(Failure.failed(error.localizedDescription)) }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let text = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            // -128 is "User canceled."
            return .failure(text.contains("-128") ? Failure.cancelled : Failure.failed(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return .success(())
    }
}
