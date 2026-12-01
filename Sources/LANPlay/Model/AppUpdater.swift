#if os(macOS)
import AppKit
import CryptoKit
import Foundation
import Security

/// Automatic updates from the GitHub releases of the public repository and from Cloudflare R2
/// (where older builds look), like LANPlay for Windows: `latest.json` and its
/// signature (ECDSA P-256 over SHA-256, made by scripts/publish-mac.sh with the key that never
/// leaves the Mac that builds). Only a signed manifest is trusted, and the downloaded app must
/// match its SHA-256, carry the same bundle ID and be signed by the same Apple team as this one.
/// The new LANPlay.app replaces this one when the user says so, or when LANPlay quits.
@MainActor
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()

    enum State: Equatable {
        case idle, checking, downloading, upToDate
        case ready(version: String, notes: String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    private static let base = URL(string: "https://pub-14ec46e075e345efb77b71cecaf5eb9f.r2.dev/mac/")!
    private static let github = URL(string: "https://github.com/buzato/lanplay/releases/latest/download/")!
    private static let publicKey = """
    -----BEGIN PUBLIC KEY-----
    MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEJl6jhQqC6PvP8w4I2SdARyktzH+S
    HZLXq8URQXkZChkaXkq0Eq3x5XgnNZs0H6pdHCleWeynKmUAQSGi2XX3HQ==
    -----END PUBLIC KEY-----
    """

    private struct Manifest: Decodable {
        let version: String
        let build: Int
        let notes: String?
        let url: String
        let sha256: String
        let size: Int
    }

    private var staged: URL?       // the new LANPlay.app, ready to swap in
    private var timer: Timer?
    private var lastCheck = Date.distantPast

    var currentBuild: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0 }
    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppUpdater.shared.installOnQuit() }
        }
    }

    /// At launch, then every 30 minutes (LANPlay can stay open for days).
    func start() {
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { _ in
            MainActor.assumeIsolated { AppUpdater.shared.check() }
        }
    }

    func check() {
        switch state {
        case .checking, .downloading, .ready: return
        default: break
        }
        guard Date().timeIntervalSince(lastCheck) > 60 else { return }
        lastCheck = Date()
        // A development build (run from Xcode or dist/) has build 1: it never replaces itself.
        guard currentBuild > 1 else { state = .upToDate; return }
        state = .checking
        Task {
            do {
                state = try await run()
            } catch {
                SessionLog.shared.write("Atualização: \(error.localizedDescription)")
                state = .failed(error.localizedDescription)
            }
        }
    }

    private enum Failure: LocalizedError {
        case signature, hash, bundle, team, unzip
        var errorDescription: String? {
            switch self {
            case .signature: "o manifesto não tem uma assinatura válida"
            case .hash: "o arquivo baixado não confere com o manifesto"
            case .bundle: "o app baixado não é o LANPlay"
            case .team: "o app baixado não foi assinado pelo mesmo time Apple"
            case .unzip: "não foi possível abrir o arquivo baixado"
            }
        }
    }

    private func fetch(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 60)
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    private func run() async throws -> State {
        let bust = "?t=\(Int(Date().timeIntervalSince1970))"
        let key = try P256.Signing.PublicKey(pemRepresentation: Self.publicKey)
        // The highest build among the sources whose manifest is signed with our key.
        var best: Manifest?
        var firstError: Error?
        for source in [Self.github, Self.base] {
            do {
                let json = try await fetch(URL(string: "latest.json" + bust, relativeTo: source)!)
                let sig = try await fetch(URL(string: "latest.sig" + bust, relativeTo: source)!)
                let signature = try P256.Signing.ECDSASignature(derRepresentation: sig)
                guard key.isValidSignature(signature, for: json) else { throw Failure.signature }
                let m = try JSONDecoder().decode(Manifest.self, from: json)
                if m.build > best?.build ?? -1 { best = m }
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        guard let m = best else { throw firstError ?? Failure.signature }
        guard m.build > currentBuild else {
            SessionLog.shared.write("Atualização: em dia (versão \(currentVersion), build \(currentBuild))")
            return .upToDate
        }
        guard !m.url.contains(".."), let url = URL(string: m.url, relativeTo: Self.base) else { throw Failure.bundle }
        state = .downloading
        let zip = try await fetch(url)
        let digest = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
        guard zip.count == m.size, digest == m.sha256.lowercased() else { throw Failure.hash }

        // Unpack next to the user's data, then check what came out before trusting it.
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LANPlay/Updates/\(m.build)", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let zipFile = folder.appendingPathComponent("LANPlay.zip")
        try zip.write(to: zipFile)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zipFile.path, folder.path]
        try ditto.run()
        ditto.waitUntilExit()
        try? FileManager.default.removeItem(at: zipFile)
        let app = folder.appendingPathComponent("LANPlay.app")
        guard ditto.terminationStatus == 0, FileManager.default.fileExists(atPath: app.path) else { throw Failure.unzip }
        guard Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier else { throw Failure.bundle }
        let team = Self.teamID(of: app)
        guard team != "invalid", team == Self.teamID(of: Bundle.main.bundleURL) else { throw Failure.team }
        staged = app
        SessionLog.shared.write("Atualização: LANPlay \(m.version) (build \(m.build)) pronta")
        return .ready(version: m.version, notes: m.notes ?? "")
    }

    /// The Apple team that signed an app (nil for ad hoc signing); the code signature must be valid.
    private static func teamID(of url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess else { return "invalid" }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return "invalid" }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Swaps the new app in once this process is gone, then (optionally) opens it.
    private func swap(relaunch: Bool) -> Bool {
        guard let staged else { return false }
        let target = Bundle.main.bundleURL.path
        let script = """
        while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
        rm -rf "$2.old" && mv "$2" "$2.old" && mv "$1" "$2" && rm -rf "$2.old" || { [ -d "$2.old" ] && [ ! -d "$2" ] && mv "$2.old" "$2"; }
        \(relaunch ? "open \"$2\"" : "")
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "lanplay-update", staged.path, target]
        do { try p.run() } catch { return false }
        self.staged = nil
        SessionLog.shared.write("Atualização: trocando o app em \(target)")
        return true
    }

    /// "Atualizar agora".
    func installNow() {
        if swap(relaunch: true) { NSApp.terminate(nil) }
    }

    private func installOnQuit() {
        if case .ready = state { _ = swap(relaunch: false) }
    }
}
#endif
