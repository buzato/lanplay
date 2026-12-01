import Foundation

/// What the PSN account is playing, from its presence. The PS5 stopped telling the LAN search
/// which game is open (its answer has no running-app fields), so this is where the home screen
/// learns the game, and often its official icon.
enum PSNPresence {
    struct Game: Equatable {
        var titleID: String      // "PPSA01284_00"
        var name: String
        var iconURL: URL?
        var platform: String     // "PS5" / "PS4"
    }

    /// PSN wants the account as a number; the app keeps it as 8 little-endian bytes in base64.
    static func accountNumber(fromBase64 b64: String) -> String? {
        guard let data = Data(base64Encoded: b64), data.count == 8 else { return nil }
        let value = data.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        return String(UInt64(littleEndian: value))
    }

    static func url(account: String) -> URL? {
        URL(string: "https://m.np.playstation.com/api/userProfile/v1/internal/users/\(account)/basicPresences?type=primary")
    }

    /// Reads the presence answer; nil when the account is not in a game.
    static func parse(_ data: Data) -> Game? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let presence = json["basicPresence"] as? [String: Any],
              let games = presence["gameTitleInfoList"] as? [[String: Any]],
              let game = games.first,
              let id = game["npTitleId"] as? String, !id.isEmpty else { return nil }
        let icon = (game["conceptIconUrl"] as? String) ?? (game["npTitleIconUrl"] as? String)
        return Game(titleID: id, name: game["titleName"] as? String ?? id,
                    iconURL: icon.flatMap(URL.init(string:)),
                    platform: game["launchPlatform"] as? String ?? game["format"] as? String ?? "")
    }

    /// Asks PSN; returns the game (or nil) and the HTTP status for the log.
    static func fetch(token: String, account: String) async -> (game: Game?, status: Int) {
        guard let url = url(account: account) else { return (nil, -1) }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.shared.data(for: req) else { return (nil, -1) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        return (status == 200 ? parse(data) : nil, status)
    }

    /// The scopes Sony says a token carries (for the log: internet play needs
    /// "pushNotification:webSocket.desktop.connect"). Never logs the token itself.
    static func tokenScopes(token: String) async -> String {
        var req = URLRequest(url: PSNAccount.tokenURL.appendingPathComponent(token))
        req.setValue(PSNAccount.basicAuthHeader, forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: req) else { return "sem resposta" }
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "HTTP \(status)" }
        let scopes = (json["scopes"] as? String) ?? (json["scope"] as? String) ?? "?"
        let expires = json["expiration"] as? String ?? "?"
        return "HTTP \(status) · escopos: \(scopes) · expira: \(expires)"
    }
}
