import Foundation

/// The PSN account's games (PlayStation app login): the ones played, and the ones bought or claimed.
enum PSNLibrary {
    struct Game: Identifiable, Hashable, Codable {
        let titleID, name, platform: String
        let imageURL: URL?
        let lastPlayed: Date?
        let minutesPlayed: Int
        /// Bought or claimed, and whether through PS Plus.
        var owned = false, plus = false
        var id: String { titleID }
        var played: Bool { minutesPlayed > 0 || lastPlayed != nil }
    }

    private struct Page: Decodable {
        struct Title: Decodable {
            let titleId: String?
            let name: String?
            let localizedName: String?
            let imageUrl: String?
            let localizedImageUrl: String?
            let category: String?
            let lastPlayedDateTime: String?
            let playDuration: String?
        }
        let titles: [Title]?
    }

    /// "PT12H30M15S" → minutes.
    static func minutes(_ iso: String?) -> Int {
        guard let iso, let t = iso.firstIndex(of: "T") else { return 0 }
        var hours = 0, mins = 0, number = ""
        for ch in iso[iso.index(after: t)...] {
            if ch.isNumber { number.append(ch); continue }
            if ch == "H" { hours = Int(number) ?? 0 } else if ch == "M" { mins = Int(number) ?? 0 }
            number = ""
        }
        return hours * 60 + mins
    }

    /// What one reading of PSN brought.
    struct Listing {
        var games: [Game]
        /// False when the list of purchases failed: only the played games are complete then.
        var purchasedRead = true
    }

    enum Failure: Error { case http(Int) }

    static func load(token: String) async throws -> [Game] { try await read(token: token).games }

    static func read(token: String) async throws -> Listing {
        var games: [Game] = []
        for offset in stride(from: 0, to: 600, by: 200) {
            var req = URLRequest(url: URL(string: "https://m.np.playstation.com/api/gamelist/v2/users/me/titles"
                + "?categories=ps4_game,ps5_native_game&limit=200&offset=\(offset)")!)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw Failure.http(status) }
            let page = try parsePlayed(data)
            games += page.games
            if page.count < 200 { break }
        }
        games.sort { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
        let purchasedRead = await addPurchased(token: token, to: &games)
        return Listing(games: games, purchasedRead: purchasedRead)
    }

    /// A page of the played games, and how many titles it had (to know when to stop).
    static func parsePlayed(_ data: Data) throws -> (games: [Game], count: Int) {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let titles = try JSONDecoder().decode(Page.self, from: data).titles ?? []
        let games = titles.compactMap { t -> Game? in
            guard let id = t.titleId, let name = t.localizedName ?? t.name else { return nil }
            let date = t.lastPlayedDateTime.flatMap { iso.date(from: $0) ?? plain.date(from: $0) }
            return Game(titleID: id, name: name,
                        platform: (t.category ?? "").contains("ps5") ? "PS5" : "PS4",
                        imageURL: URL(string: t.localizedImageUrl ?? t.imageUrl ?? ""),
                        lastPlayed: date, minutesPlayed: minutes(t.playDuration))
        }
        return (games, titles.count)
    }

    /// Adds the games bought or claimed and never opened, from the web library's own query: a stored
    /// query, named by its hash. Any failure leaves `games` as they were.
    private static func addPurchased(token: String, to games: inout [Game]) async -> Bool {
        let size = 100
        var start = 0
        for page in 0..<20 {
            var c = URLComponents(string: "https://web.np.playstation.com/api/graphql/v1/op")!
            c.queryItems = [
                .init(name: "operationName", value: "getPurchasedGameList"),
                .init(name: "variables", value: "{\"isActive\":true,\"platform\":[\"ps4\",\"ps5\"],\"size\":\(size),\"start\":\(start),"
                    + "\"sortBy\":\"ACTIVE_DATE\",\"sortDirection\":\"desc\"}"),
                .init(name: "extensions", value: "{\"persistedQuery\":{\"version\":1,\"sha256Hash\":"
                    + "\"827a423f6a8ddca4107ac01395af2ec0eafd8396fc7fa204aaf9b7ed2eefa168\"}}"),
            ]
            var req = URLRequest(url: c.url!)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let answer = try? await URLSession.shared.data(for: req)
            let status = (answer?.1 as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let data = answer?.0, let list = parsePurchased(data) else {
                SessionLog.shared.write("Jogos comprados: a PSN não devolveu a lista (HTTP \(status), página \(page))")
                return false
            }
            merge(purchased: list.games, into: &games)
            if list.count == 0 { break }
            start += list.count
        }
        return true
    }

    /// A page of purchases; nil when it is not the expected answer.
    static func parsePurchased(_ data: Data) -> (games: [Game], count: Int)? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = (json["data"] as? [String: Any])?["purchasedTitlesRetrieve"] as? [String: Any],
              let entries = list["games"] as? [Any] else { return nil }
        let games = entries.compactMap { entry -> Game? in
            guard let t = entry as? [String: Any],
                  let id = t["titleId"] as? String, !id.isEmpty, let name = t["name"] as? String, !name.isEmpty else { return nil }
            let image = (t["image"] as? [String: Any])?["url"] as? String ?? ""
            return Game(titleID: id, name: name,
                        platform: (t["platform"] as? String)?.uppercased() == "PS4" ? "PS4" : "PS5",
                        imageURL: URL(string: image), lastPlayed: nil, minutesPlayed: 0,
                        owned: true, plus: t["membership"] as? String == "PS_PLUS")
        }
        return (games, entries.count)
    }

    /// Marks the known games as owned and appends the rest.
    static func merge(purchased: [Game], into games: inout [Game]) {
        func key(_ id: String) -> Substring { id.prefix { $0 != "_" } } // "PPSA01547_00" → "PPSA01547"
        var known: [Substring: Int] = [:]
        for (i, g) in games.enumerated() { known[key(g.titleID)] = i }
        for g in purchased {
            if let i = known[key(g.titleID)] {
                games[i].owned = true
                games[i].plus = g.plus
            } else {
                known[key(g.titleID)] = games.count
                games.append(g)
            }
        }
    }

    /// The name without accents, case, symbols and spaces; nil without latin letters (never joined then).
    static func nameKey(_ name: String) -> String? {
        let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        var key = String.UnicodeScalarView()
        key.append(contentsOf: plain.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        guard key.contains(where: { ("a"..."z").contains($0) }) else { return nil }
        return String(key)
    }

    /// PSN lists the PS4 and the PS5 editions apart. One card per game: the edition already played,
    /// else the PS5's. What was played always stays; `keepBoth` (a PS4 is paired) joins nothing.
    static func oneEdition(_ games: [Game], keepBoth: Bool = false) -> [Game] {
        guard !keepBoth else { return games }
        let keys = games.map { nameKey($0.name) }
        var best: [String: Int] = [:]
        for (i, game) in games.enumerated() {
            guard let key = keys[i] else { continue }
            guard let j = best[key] else { best[key] = i; continue }
            let kept = games[j]
            if kept.played != game.played ? game.played : kept.platform != "PS5" && game.platform == "PS5" { best[key] = i }
        }
        return games.indices.filter { i in keys[i].map { best[$0] == i } ?? true || games[i].played }.map { games[$0] }
    }
}

extension PSNLibrary {
    enum LaunchError: LocalizedError {
        case noConsole, refused(Int), failed(String)
        var errorDescription: String? {
            switch self {
            case .noConsole: "A PSN não mostrou nenhum PS5 nesta conta."
            case .refused(let code): "A PSN recusou o pedido para abrir o jogo (HTTP \(code))."
            case .failed(let why): "O console não abriu o jogo (\(why))."
            }
        }
    }

    private static let nav = "https://web.np.playstation.com/api/cloudAssistedNavigation/v2/users/me/"

    private static func request(_ url: String, token: String, body: Data? = nil) async throws -> (Int, [String: Any]) {
        var req = URLRequest(url: URL(string: url)!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("RpNetHttpUtilImpl", forHTTPHeaderField: "User-Agent")
        if let body {
            req.httpMethod = "POST"
            req.httpBody = body
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, json)
    }

    /// Starts a game on the PS5 through PSN, like the PlayStation app (the console may be in rest
    /// mode). `sent` runs once PSN accepted the command, so connecting can start while it wakes.
    static func launch(titleID: String, console: String, token: String, sent: @escaping @MainActor () -> Void) async throws {
        let (_, clients) = try await request(nav + "clients?platform=PS5&includeFields=device&limit=10&offset=0", token: token)
        let list = clients["clients"] as? [[String: Any]] ?? []
        let named = list.first { (($0["device"] as? [String: Any])?["name"] as? String)?.caseInsensitiveCompare(console) == .orderedSame }
        guard let duid = (named ?? list.first)?["duid"] as? String else { throw LaunchError.noConsole }
        let id = String(titleID.split(separator: "_").first ?? Substring(titleID))
        let body = try JSONSerialization.data(withJSONObject: ["commandDetail": [
            "platform": "PS5", "duid": duid, "commandType": "launchTitle", "parameters": ["titleIds": [id]]]])
        let (code, posted) = try await request(nav + "commands", token: token, body: body)
        guard (200..<300).contains(code), let command = posted["commandId"] as? String else { throw LaunchError.refused(code) }
        SessionLog.shared.write("Abrir jogo \(id): pedido aceito pela PSN")
        await sent()
        for _ in 0..<16 {
            try await Task.sleep(for: .milliseconds(1500))
            let (_, state) = try await request(nav + "commands?platform=PS5&commandIds=\(command)"
                + "&includeFields=actions%2CcommandDetail&commandStatus=executing%2Ccompleted", token: token)
            let one = (state["commands"] as? [[String: Any]])?.first ?? state["command"] as? [String: Any] ?? [:]
            let status = one["commandStatus"] as? String ?? "", result = one["commandResult"] as? String ?? ""
            let bad = ["failed", "failure", "error", "rejected"]
            if status == "completed" && !bad.contains(result) { SessionLog.shared.write("Abrir jogo \(id): confirmado"); return }
            if ["failed", "rejected", "cancelled"].contains(status) || bad.contains(result) {
                throw LaunchError.failed(result.isEmpty ? status : result)
            }
        }
    }
}

/// The library the screens show: read from PSN, kept on disk so the covers are there at once, with the favourites.
@MainActor
final class GameLibrary: ObservableObject {
    /// One entry per game, the last played first.
    @Published private(set) var games: [PSNLibrary.Game] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    /// Title IDs, normalized (GameArt.normalized).
    @Published private(set) var favorites: Set<String> = []
    /// A fresh PSN token (set by the app); nil or throwing: no login.
    var token: (() async throws -> String)?
    /// With a PS4 paired, its editions matter too.
    var keepBothEditions = false { didSet { if keepBothEditions != oldValue { publish() } } }
    /// Replaced in tests.
    var read: (String) async throws -> PSNLibrary.Listing = { try await PSNLibrary.read(token: $0) }
    var log: (String) -> Void = { SessionLog.shared.write($0) }

    static let maxAge: TimeInterval = 6 * 3600
    private struct Cache: Codable {
        var readAt: Date
        var games: [PSNLibrary.Game]
    }
    /// Every edition, as read.
    private var all: [PSNLibrary.Game] = []
    private var readAt: Date?
    private var reading: Task<Void, Never>?
    /// Changes when the list is forgotten: what an older reading brings is thrown away.
    private var generation = 0
    private let cacheFile, favoritesFile: URL

    /// `folder` nil: Application Support/LANPlay. Tests pass their own.
    init(folder: URL? = nil) {
        #if os(tvOS)
        let base = FileManager.SearchPathDirectory.cachesDirectory // the only one an Apple TV lets apps write
        #else
        let base = FileManager.SearchPathDirectory.applicationSupportDirectory
        #endif
        let dir = folder ?? FileManager.default.urls(for: base, in: .userDomainMask)[0].appendingPathComponent("LANPlay", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        cacheFile = dir.appendingPathComponent("library.json")
        favoritesFile = dir.appendingPathComponent("favorites.json")
        if let data = try? Data(contentsOf: cacheFile), let cache = try? JSONDecoder().decode(Cache.self, from: data) {
            all = cache.games
            readAt = cache.readAt
        }
        if let data = try? Data(contentsOf: favoritesFile), let ids = try? JSONDecoder().decode([String].self, from: data) {
            favorites = Set(ids)
        }
        publish()
    }

    /// Reads PSN again when the list is older than 6 hours, or always with `force`.
    func load(force: Bool = false) async {
        if let reading { return await reading.value } // never two at once
        guard let token else { return }
        if !force, let readAt, Date().timeIntervalSince(readAt) < Self.maxAge { return }
        let task = Task { await refresh(token) }
        reading = task
        await task.value
    }

    /// Drops the list and its copy on disk (another account); the favourites stay.
    func forget() {
        generation += 1
        reading?.cancel()
        reading = nil
        loading = false
        error = nil
        all = []
        readAt = nil
        try? FileManager.default.removeItem(at: cacheFile)
        publish()
    }

    private func refresh(_ token: () async throws -> String) async {
        let started = generation
        loading = true
        defer { if started == generation { loading = false; reading = nil } }
        do {
            var listing = try await read(try await token())
            guard started == generation else { return }
            if !listing.purchasedRead {
                // The never opened ones of last time stay until the purchases can be read again.
                PSNLibrary.merge(purchased: all.filter { $0.owned && !$0.played }, into: &listing.games)
            }
            all = listing.games
            readAt = Date()
            error = nil
            publish()
            save(Cache(readAt: Date(), games: all), to: cacheFile)
            log("Biblioteca PSN: \(games.count) jogos")
        } catch {
            guard started == generation else { return }
            self.error = Self.message(error)
            if let message = self.error { log("Biblioteca PSN: \(message)") }
        }
    }

    /// Nil when there is no login: the screens say that by themselves.
    static func message(_ error: Error) -> String? {
        switch error {
        case PSNAppLogin.Failure.noToken, PSNAppLogin.Failure.expiredLogin: nil
        case PSNLibrary.Failure.http(let code): "A PSN não devolveu a lista de jogos (HTTP \(code))."
        case is URLError: "Sem conexão com a PSN. Confira a internet e tente de novo."
        default: "A PSN não devolveu a lista de jogos."
        }
    }

    private func publish() {
        let ordered = all.enumerated().sorted {
            let a = $0.element.lastPlayed ?? .distantPast, b = $1.element.lastPlayed ?? .distantPast
            return a != b ? a > b : $0.offset < $1.offset
        }.map(\.element)
        let joined = PSNLibrary.oneEdition(ordered, keepBoth: keepBothEditions)
        if joined != games { games = joined }
    }

    private func save<T: Encodable>(_ value: T, to file: URL) {
        if let data = try? JSONEncoder().encode(value) { try? data.write(to: file, options: .atomic) }
    }

    func isFavorite(_ titleID: String) -> Bool { favorites.contains(GameArt.normalized(titleID)) }
    func toggleFavorite(_ titleID: String) {
        let id = GameArt.normalized(titleID)
        guard !id.isEmpty else { return }
        if favorites.remove(id) == nil { favorites.insert(id) }
        save(favorites.sorted(), to: favoritesFile)
    }

    /// Ready data for the tests that draw the screens.
    func seed(_ games: [PSNLibrary.Game], favorites: [String] = [], loading: Bool = false, error: String? = nil) {
        all = games
        self.favorites = Set(favorites.map(GameArt.normalized))
        self.loading = loading
        self.error = error
        publish()
    }
}
