import Foundation

/// A registered console. The keys are saved in the user's Application Support folder
/// (chmod 600), never sent anywhere except to the console itself.
struct Console: Codable, Identifiable, Hashable {
    var id = UUID()
    var nickname: String
    var host: String
    var ps5: Bool
    var registKey: Data      // 16 bytes
    var rpKey: Data          // 16 bytes ("morning")
    var mac: Data
    var accountID: Data      // 8 bytes
    /// Settings for this console only; nil uses the global ones.
    var settings: StreamSettings?
    /// PSN device id (32 bytes), learned the first time it is reached over the internet.
    var duid: Data?
    /// Address of the home from outside (public IP or a DDNS name), with the Remote Play ports
    /// forwarded to the console. Used before PSN when the console is not on this network.
    var externalHost: String?
    /// The last game seen running on it (LAN search), for the home screen.
    var lastGame: SeenGame?
}

/// A game seen running on a console: when it first showed up and when it was last seen.
struct SeenGame: Codable, Hashable {
    var titleID: String
    var name: String
    var firstSeen: Date
    var lastSeen: Date

    /// Folds in what the LAN search reports now. Returns nil when nothing needs saving (same game,
    /// last saved under a minute ago), so the store is not rewritten twice a second.
    static func update(_ old: SeenGame?, titleID: String, name: String, now: Date = Date()) -> SeenGame? {
        guard !titleID.isEmpty else { return nil }
        guard let old, old.titleID == titleID else {
            return SeenGame(titleID: titleID, name: name.isEmpty ? titleID : name, firstSeen: now, lastSeen: now)
        }
        // Seen again after a long gap (console slept, game reopened): a new run starts now.
        if now.timeIntervalSince(old.lastSeen) > 10 * 60 {
            return SeenGame(titleID: titleID, name: name.isEmpty ? old.name : name, firstSeen: now, lastSeen: now)
        }
        guard now.timeIntervalSince(old.lastSeen) >= 60 else { return nil }
        var next = old
        next.lastSeen = now
        if !name.isEmpty { next.name = name }
        return next
    }
}

struct StreamSettings: Codable, Hashable {
    /// libchiaki presets. The PS5 Remote Play service only offers 1920×1080: asking it for
    /// 1440p or 4K makes the console fail to start video capture ("AvCap failed to initialize").
    enum Resolution: Int, Codable, CaseIterable, Identifiable {
        case p720 = 3, p1080 = 4
        var id: Int { rawValue }
        var label: String { self == .p720 ? "720p" : "1080p" }

        init(from decoder: Decoder) throws {
            // Settings saved while 1440p/4K were offered (raw 5 and 6) come back as 1080p.
            let raw = try decoder.singleValueContainer().decode(Int.self)
            self = Resolution(rawValue: raw) ?? .p1080
        }
    }
    var resolution: Resolution = .p1080
    var fps: Int = 60
    var bitrateKbps: Int = 20_000
    var hevc = true
    var hdr = true          // only used with HEVC; the PS5 sends SDR when the game or console has HDR off
    var showOverlay = true
    var renderer: VideoRendererMode = .superResolution
    var pacing: FramePacing = .immediate
    var spatialAudio = false
    var usbHaptics = true
    var mouseSensitivity: Float = 1
    var audioBufferMs = 30
    var trackpadTouchpad = true
    var lightMode: LightMode = .console
    var lightColor: [Float] = [0, 0.35, 1]   // RGB 0...1
    var mapping = ButtonMapping()
    var scaling: VideoScaling = .fit
    /// Turn AWDL (AirDrop, Handoff, Sidecar) off while playing; asks for the admin password once per launch.
    var disableAWDL = false
    /// Experimental: games below 60 fps get an in-between image instead of each repeat (+16 ms).
    var interpolation = false
    /// Contrast-adaptive sharpening, 0 (off) to 1.
    var sharpness: Float = 0
    /// HDR light multiplier (0.5 dimmer ... 2 brighter).
    var hdrBrightness: Float = 1
    /// Ask the console for SDR when the screen cannot show HDR: its tone mapping beats ours.
    var sdrOnNonHDRScreens = true
    /// Screen to play on (its name), full screen when the session starts; nil keeps the window as it is.
    var playScreen: String?
    /// Keep the last stretch for "save clip" (asks the console for a keyframe every 10 s).
    var clipBuffer = false
    /// Wait for the display refresh. Off by default: measured 13 ms arrival → screen against 25 ms
    /// with it on (immediate mode); the picture may tear in fast scenes.
    var vsync = false
    /// Clip length in seconds: 30, 60 or 120.
    var clipSeconds = 30
    /// Also put each clip in the Photos library.
    var clipsToPhotos = false
    /// The status bar during a game: which fields (OverlayField keys; nil = the defaults) and where.
    var overlayFields: [String]?
    var overlayAtBottom = false

    // Older saved settings lack the newer keys.
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        resolution = try c.decodeIfPresent(Resolution.self, forKey: .resolution) ?? .p1080
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? 60
        bitrateKbps = min(50_000, try c.decodeIfPresent(Int.self, forKey: .bitrateKbps) ?? 20_000)
        hevc = try c.decodeIfPresent(Bool.self, forKey: .hevc) ?? true
        hdr = try c.decodeIfPresent(Bool.self, forKey: .hdr) ?? true
        showOverlay = try c.decodeIfPresent(Bool.self, forKey: .showOverlay) ?? true
        renderer = try c.decodeIfPresent(VideoRendererMode.self, forKey: .renderer) ?? .superResolution
        pacing = try c.decodeIfPresent(FramePacing.self, forKey: .pacing) ?? .immediate
        spatialAudio = try c.decodeIfPresent(Bool.self, forKey: .spatialAudio) ?? false
        usbHaptics = try c.decodeIfPresent(Bool.self, forKey: .usbHaptics) ?? true
        mouseSensitivity = try c.decodeIfPresent(Float.self, forKey: .mouseSensitivity) ?? 1
        audioBufferMs = try c.decodeIfPresent(Int.self, forKey: .audioBufferMs) ?? 30
        trackpadTouchpad = try c.decodeIfPresent(Bool.self, forKey: .trackpadTouchpad) ?? true
        lightMode = try c.decodeIfPresent(LightMode.self, forKey: .lightMode) ?? .console
        lightColor = try c.decodeIfPresent([Float].self, forKey: .lightColor) ?? [0, 0.35, 1]
        mapping = (try? c.decodeIfPresent(ButtonMapping.self, forKey: .mapping)) ?? ButtonMapping()
        scaling = (try? c.decodeIfPresent(VideoScaling.self, forKey: .scaling)) ?? .fit
        disableAWDL = try c.decodeIfPresent(Bool.self, forKey: .disableAWDL) ?? false
        interpolation = try c.decodeIfPresent(Bool.self, forKey: .interpolation) ?? false
        sharpness = try c.decodeIfPresent(Float.self, forKey: .sharpness) ?? 0
        hdrBrightness = try c.decodeIfPresent(Float.self, forKey: .hdrBrightness) ?? 1
        sdrOnNonHDRScreens = try c.decodeIfPresent(Bool.self, forKey: .sdrOnNonHDRScreens) ?? true
        playScreen = try c.decodeIfPresent(String.self, forKey: .playScreen)
        clipBuffer = try c.decodeIfPresent(Bool.self, forKey: .clipBuffer) ?? false
        clipSeconds = try c.decodeIfPresent(Int.self, forKey: .clipSeconds) ?? 30
        vsync = try c.decodeIfPresent(Bool.self, forKey: .vsync) ?? false
        clipsToPhotos = try c.decodeIfPresent(Bool.self, forKey: .clipsToPhotos) ?? false
        overlayFields = try c.decodeIfPresent([String].self, forKey: .overlayFields)
        overlayAtBottom = try c.decodeIfPresent(Bool.self, forKey: .overlayAtBottom) ?? false
    }
}

@MainActor
final class Store: ObservableObject {
    @Published var consoles: [Console] = [] { didSet { save() } }
    @Published var settings = StreamSettings() { didSet { save() } }
    @Published var accountIDBase64: String = "" { didSet { save() } }
    /// Console to connect to as soon as the app opens (nil: wait on the home screen).
    @Published var autoConnectID: UUID? { didSet { save() } }
    /// Settings per game, by the name the console reports (e.g. "Grand Theft Auto VI").
    @Published var gameProfiles: [String: StreamSettings] = [:] { didSet { save() } }
    /// Discord application ID for "Playing …" on Discord; empty turns it off.
    @Published var discordAppID: String = "" { didSet { save() } }
    /// Notify when a console turns on or opens a game (not while playing or waking it from here).
    @Published var notifyConsole = true { didSet { save() } }

    /// Which settings a session uses: the running game's, then the console's, then the general ones.
    func settings(for console: Console, game: String?) -> (settings: StreamSettings, profile: String?) {
        if let game, !game.isEmpty, let profile = gameProfiles[game] { return (profile, game) }
        return (console.settings ?? settings, nil)
    }

    private struct Snapshot: Codable {
        var consoles: [Console]
        var settings: StreamSettings
        var accountIDBase64: String
        var autoConnectID: UUID?
        var gameProfiles: [String: StreamSettings]?
        var discordAppID: String?
        var notifyConsole: Bool?
    }

    private let url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LANPlay", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("state.json")
    }()
    private var loading = false
    /// Tests use a store that never touches the disk.
    private var inMemory = false

    init(inMemory: Bool) {
        self.inMemory = inMemory
    }

    init() {
        loading = true
        if let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(Snapshot.self, from: data) {
            consoles = s.consoles
            settings = s.settings
            accountIDBase64 = s.accountIDBase64
            autoConnectID = s.autoConnectID
            gameProfiles = s.gameProfiles ?? [:]
            discordAppID = s.discordAppID ?? ""
            notifyConsole = s.notifyConsole ?? true
        }
        loading = false
    }

    private func save() {
        guard !loading, !inMemory else { return }
        let s = Snapshot(consoles: consoles, settings: settings, accountIDBase64: accountIDBase64, autoConnectID: autoConnectID, gameProfiles: gameProfiles, discordAppID: discordAppID, notifyConsole: notifyConsole)
        guard let data = try? JSONEncoder().encode(s) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
