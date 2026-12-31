import Foundation

/// The PSN account's games (PlayStation app login): the ones played, and the ones bought or claimed.
enum PSNLibrary {
    struct Game: Identifiable, Hashable {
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

    static func load(token: String) async throws -> [Game] {
        var games: [Game] = []
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        for offset in stride(from: 0, to: 600, by: 200) {
            var req = URLRequest(url: URL(string: "https://m.np.playstation.com/api/gamelist/v2/users/me/titles"
                + "?categories=ps4_game,ps5_native_game&limit=200&offset=\(offset)")!)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let titles = try JSONDecoder().decode(Page.self, from: data).titles ?? []
            for t in titles {
                guard let id = t.titleId, let name = t.localizedName ?? t.name else { continue }
                let date = t.lastPlayedDateTime.flatMap { iso.date(from: $0) ?? plain.date(from: $0) }
                games.append(Game(titleID: id, name: name,
                                  platform: (t.category ?? "").contains("ps5") ? "PS5" : "PS4",
                                  imageURL: URL(string: t.localizedImageUrl ?? t.imageUrl ?? ""),
                                  lastPlayed: date, minutesPlayed: minutes(t.playDuration)))
            }
            if titles.count < 200 { break }
        }
        return games.sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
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

    /// `folder` nil: Application Support/LANPlay. Tests pass their own.
    init(folder: URL? = nil) {}

    /// Reads PSN again when the list is older than 6 hours, or always with `force`.
    func load(force: Bool = false) async {}
    func isFavorite(_ titleID: String) -> Bool { favorites.contains(GameArt.normalized(titleID)) }
    func toggleFavorite(_ titleID: String) {}
}
