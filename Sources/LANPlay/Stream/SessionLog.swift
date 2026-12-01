import Foundation

/// Writes the session log (libchiaki messages and the app's own decisions) to
/// ~/Library/Logs/LANPlay/session.log, so a failed connection can be looked at afterwards.
/// The file starts fresh each time the app opens and is capped at 2 MB.
final class SessionLog: @unchecked Sendable {
    static let shared = SessionLog()

    let url: URL
    private let queue = DispatchQueue(label: "lanplay.log")
    private var handle: FileHandle?
    private var written = 0
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private init() {
        // ~/Library/Logs/LANPlay on the Mac; the app's own Library/Logs on iPhone, iPad and Apple TV.
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/LANPlay")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("session.log")
        // Keep the previous run's log next to the new one, for looking back after a failure.
        let previous = dir.appendingPathComponent("session.previous.log")
        try? FileManager.default.removeItem(at: previous)
        try? FileManager.default.moveItem(at: url, to: previous)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
    }

    func write(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)\n"
        queue.async { [self] in
            guard written < 2_000_000, let data = line.data(using: .utf8) else { return }
            handle?.write(data)
            written += data.count
        }
    }
}
