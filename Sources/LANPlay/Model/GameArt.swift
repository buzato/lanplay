import CryptoKit
import Foundation
import ImageIO

/// Cover art for the game running on a console, by its title ID ("PPSA01284", "CUSA00419").
///
/// Sony has no open cover API, so this tries, in order:
/// 1. the cache in ~/Library/Caches/dev.buzato.lanplay/covers;
/// 2. the PSN catalog the PlayStation app uses, when logged in to PSN (best for recent PS5 games);
/// 3. the PlayStation Store's old title API (PS4 games and PS5 games up to about 2022);
/// 4. Sony's title metadata server (PS4 games only).
/// A title nobody had is not asked for again for a day.
@MainActor
final class GameArt: ObservableObject {
    static let shared = GameArt()

    @Published private(set) var covers: [String: CGImage] = [:]
    /// Gives a fresh PSN access token when logged in (set by the app).
    var psnToken: (() async throws -> String)?

    private var loading: Set<String> = []
    /// Icons PSN presence pointed at, tried before everything else.
    private var hinted: [String: URL] = [:]

    /// Bumped when a small copy gets ready, for the grids to draw it.
    @Published private(set) var thumbnailsReady = 0
    private let thumbnails: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.totalCostLimit = 128 << 20 // about 120 covers of 512 px
        return c
    }()
    private var shrinking: Set<String> = []
    private var noThumbnail: Set<String> = []
    private var downloads: [String: Task<Data?, Never>] = [:]
    private var badHints: Set<URL> = []
    private var busy = 0
    private var queue: [CheckedContinuation<Void, Never>] = []

    /// PSN presence gave an icon for this title: use it first.
    func hint(_ url: URL, for titleID: String) {
        let id = Self.normalized(titleID)
        guard !id.isEmpty, hinted[id] != url else { return }
        hinted[id] = url
        if covers[id] == nil, !loading.contains(id) {
            // A miss cached before the hint came should not block it.
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(id + ".none"))
            loading.insert(id)
            Task { await load(id) }
        }
    }
    private let dir: URL
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 10
        return URLSession(configuration: c)
    }()

    init(cacheDir: URL? = nil) {
        dir = cacheDir ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dev.buzato.lanplay/covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// The cover if already known; otherwise starts looking for it and publishes it when found.
    func cover(for titleID: String) -> CGImage? {
        let id = Self.normalized(titleID)
        guard !id.isEmpty else { return nil }
        if let image = covers[id] { return image }
        if !loading.contains(id) {
            loading.insert(id)
            Task { await load(id) }
        }
        return nil
    }

    /// The cached image file's bytes (for the widget and notifications), once the cover is known.
    func cachedData(for titleID: String) -> Data? {
        let id = Self.normalized(titleID)
        guard !id.isEmpty, covers[id] != nil else { return nil }
        return try? Data(contentsOf: dir.appendingPathComponent(id + ".img"))
    }

    /// "PPSA01284" → "PPSA01284_00"; already suffixed IDs stay.
    nonisolated static func normalized(_ titleID: String) -> String {
        let t = titleID.trimmingCharacters(in: .whitespaces).uppercased()
        guard !t.isEmpty else { return "" }
        return t.contains("_") ? t : t + "_00"
    }

    /// A copy of about 512 px for grids, full covers being too big to keep by the dozen. `hint` is the
    /// image PSN listed for the game. Nil while loading; `thumbnailsReady` changes when it arrives.
    func thumbnail(for titleID: String, hint url: URL? = nil) -> CGImage? {
        let id = Self.normalized(titleID)
        guard !id.isEmpty else { return nil }
        if let url, hinted[id] == nil {
            hinted[id] = url
            noThumbnail.remove(id)
        }
        if let image = thumbnails.object(forKey: id as NSString) { return image }
        if !shrinking.contains(id), !noThumbnail.contains(id) {
            shrinking.insert(id)
            Task { await makeThumbnail(id) }
        }
        return nil
    }

    /// Ready pictures for the tests that draw the screens; nil: this title has none.
    func seedThumbnail(_ image: CGImage?, for titleID: String) {
        let id = Self.normalized(titleID)
        if let image { thumbnails.setObject(image, forKey: id as NSString) } else { noThumbnail.insert(id) }
    }

    private func makeThumbnail(_ id: String) async {
        defer { shrinking.remove(id) }
        let file = dir.appendingPathComponent(id + ".img")
        var image = await Task.detached { (try? Data(contentsOf: file)).flatMap { Self.shrink($0) } }.value
        if image == nil, let data = await download(id) {
            image = await Task.detached { Self.shrink(data) }.value
        }
        guard let image else { noThumbnail.insert(id); return }
        thumbnails.setObject(image, forKey: id as NSString, cost: image.bytesPerRow * image.height)
        thumbnailsReady &+= 1
    }

    private func load(_ id: String) async {
        defer { loading.remove(id) }
        let file = dir.appendingPathComponent(id + ".img")
        if let data = try? Data(contentsOf: file), let image = Self.decode(data) {
            covers[id] = image
            return
        }
        if let data = await download(id), let image = Self.decode(data) { covers[id] = image }
    }

    /// Fetches the cover and keeps it on disk: once per title at a time, and a few titles at a time.
    private func download(_ id: String) async -> Data? {
        if let task = downloads[id] { return await task.value }
        let task = Task { await fetch(id) }
        downloads[id] = task
        let data = await task.value
        downloads[id] = nil
        return data
    }

    private func fetch(_ id: String) async -> Data? {
        // The newest asked for goes first: it is what is on screen.
        if busy >= 4 { await withCheckedContinuation { queue.append($0) } } else { busy += 1 }
        defer { if let next = queue.popLast() { next.resume() } else { busy -= 1 } }

        let file = dir.appendingPathComponent(id + ".img"), miss = dir.appendingPathComponent(id + ".none")
        func keep(_ url: URL) async -> Data? {
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200, Self.decode(data) != nil else { return nil }
            try? data.write(to: file, options: .atomic)
            try? FileManager.default.removeItem(at: miss)
            return data
        }
        if let url = hinted[id], !badHints.contains(url) {
            if let data = await keep(url) { return data }
            badHints.insert(url)
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: miss.path),
           let date = attrs[.modificationDate] as? Date, Date().timeIntervalSince(date) < 24 * 3600 { return nil }
        for url in await candidateURLs(id) where !badHints.contains(url) {
            if let data = await keep(url) { return data }
        }
        FileManager.default.createFile(atPath: miss.path, contents: nil)
        return nil
    }

    /// Image URLs worth trying, best first.
    private func candidateURLs(_ id: String) async -> [URL] {
        var urls: [URL] = []
        let region = Locale.current.region?.identifier ?? "US"
        let language = Locale.current.language.languageCode?.identifier ?? "en"

        if let psnToken, let token = try? await psnToken(),
           let catalog = URL(string: "https://m.np.playstation.com/api/catalog/v2/titles/\(id)/concepts?country=\(region)&language=\(language)-\(region)") {
            var req = URLRequest(url: catalog)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let (data, response) = try? await session.data(for: req), (response as? HTTPURLResponse)?.statusCode == 200 {
                urls += Self.catalogImages(data)
            }
        }
        for (r, l) in [(region, language), ("US", "en")] {
            guard let store = Self.storeURL(id, region: r, language: l),
                  let (data, response) = try? await session.data(from: store),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            urls += Self.storeImages(data)
            if !urls.isEmpty { break }
        }
        if id.hasPrefix("CUSA"), let tmdb = Self.tmdbURL(id),
           let (data, response) = try? await session.data(from: tmdb), (response as? HTTPURLResponse)?.statusCode == 200 {
            urls += Self.tmdbImages(data)
        }
        return urls
    }

    // MARK: Sources (static so the tests can check them)

    nonisolated static func storeURL(_ id: String, region: String, language: String) -> URL? {
        URL(string: "https://store.playstation.com/store/api/chihiro/00_09_000/titlecontainer/\(region)/\(language)/19/\(id)")
    }

    /// The store's `images` list; every entry is cover art of some size.
    nonisolated static func storeImages(_ data: Data) -> [URL] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let images = json["images"] as? [[String: Any]] else { return [] }
        return images.compactMap { ($0["url"] as? String).flatMap(URL.init(string:)) }
    }

    /// PSN catalog: picks the cover-like images out of the concept's media, wherever they sit.
    nonisolated static func catalogImages(_ data: Data) -> [URL] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var found: [(type: String, url: String)] = []
        func walk(_ v: Any) {
            if let d = v as? [String: Any] {
                if let type = d["type"] as? String, let url = d["url"] as? String, url.hasPrefix("http") { found.append((type, url)) }
                d.values.forEach(walk)
            } else if let a = v as? [Any] {
                a.forEach(walk)
            }
        }
        walk(json)
        let preference = ["GAMEHUB_COVER_ART", "PORTRAIT_BANNER", "MASTER", "FOUR_BY_THREE_BANNER", "SIXTEEN_BY_NINE_BANNER"]
        return found
            .sorted { (preference.firstIndex(of: $0.type) ?? 99) < (preference.firstIndex(of: $1.type) ?? 99) }
            .filter { preference.contains($0.type) }
            .compactMap { URL(string: $0.url) }
    }

    /// Sony's title metadata server (PS4): the path carries an HMAC of the title ID.
    nonisolated static func tmdbURL(_ id: String) -> URL? {
        let key = SymmetricKey(data: Data(hex: "F5DE66D2680E255B2DF79E74F890EBF349262F618BCAE2A9ACCDEE5156CE8DF2CDF2D48C71173CDC2594465B87405D197CF1AED3B7E9671EEB56CA6753C2E6B0"))
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(id.utf8), using: key)
        let hash = mac.map { String(format: "%02X", $0) }.joined()
        return URL(string: "https://tmdb.np.dl.playstation.net/tmdb2/\(id)_\(hash)/\(id).json")
    }

    nonisolated static func tmdbImages(_ data: Data) -> [URL] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var urls: [String] = []
        if let icons = json["icons"] as? [[String: Any]] { urls += icons.compactMap { $0["icon"] as? String } }
        if let icon = json["icon"] as? String { urls.append(icon) }
        return urls.compactMap(URL.init(string:))
    }

    /// Decodes a smaller copy right away, for use off the main thread.
    nonisolated static func shrink(_ data: Data, side: Int = 512) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    nonisolated static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

private extension Data {
    init(hex: String) {
        var bytes: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex, let next = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) {
            bytes.append(UInt8(hex[i..<next], radix: 16) ?? 0)
            i = next
        }
        self.init(bytes)
    }
}
