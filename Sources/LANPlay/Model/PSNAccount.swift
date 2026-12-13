import Foundation

/// Gets the PSN account ID the console needs for pairing, using the same OAuth
/// client as the official Remote Play app (as chiaki-ng does).
enum PSNAccount {
    static let clientID = "ba495a24-818c-472b-b12d-ff231c1b5745"
    static let clientSecret = "mvaiZkRsAsI1IBkY"
    static let redirect = "https://remoteplay.dl.playstation.net/remoteplay/redirect"
    static let scope = "psn:clientapp referenceDataService:countryConfig.read pushNotification:webSocket.desktop.connect sessionManager:remotePlaySession.system.update"
    static let tokenURL = URL(string: "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/token")!
    /// The npsso login gets its code from the v3 authorize, which only the v3 token endpoint accepts
    /// (the old one answers invalid_grant). A v3 token, though, is refused (403) by the push
    /// notifications that internet play needs, so the sign-in page asks the 2.0 authorize instead.
    static let tokenURLv3 = URL(string: "https://ca.account.sony.com/api/authz/v3/oauth/token")!

    /// The 2.0 authorize page of the Remote Play app, with a client device id. Without the `duid`
    /// the token reads the push server's address, but the push WebSocket answers 403 and internet
    /// play cannot start. `prompt` = always asks for the login even when Sony is already signed in.
    static func authorizeURL(prompt: Bool) -> URL {
        var c = URLComponents(string: "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/authorize")!
        c.queryItems = [
            .init(name: "service_entity", value: "urn:service-entity:psn"),
            .init(name: "response_type", value: "code"),
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "scope", value: scope),
            .init(name: "request_locale", value: "pt_BR"),
            .init(name: "ui", value: "pr"),
            .init(name: "service_logo", value: "ps"),
            .init(name: "layout_type", value: "popup"),
            .init(name: "smcid", value: "remoteplay"),
            .init(name: "PlatformPrivacyWs1", value: "minimal"),
            .init(name: "duid", value: clientDuid()),
        ] + (prompt ? [.init(name: "prompt", value: "always")] : [])
        return c.url!
    }

    /// A client device id like chiaki-ng's (chiaki_holepunch_generate_client_device_uid).
    static func clientDuid() -> String {
        "0000000700410080" + (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    static var loginURL: URL { authorizeURL(prompt: true) }

    enum Failure: LocalizedError {
        case badRedirect, noToken, noUserID, badNpsso
        var errorDescription: String? {
            switch self {
            case .badRedirect: "O endereço colado não tem o código de login. Copie o endereço inteiro da página em branco depois do login."
            case .noToken: "A PSN não devolveu o token de acesso."
            case .noUserID: "A PSN não devolveu o ID da conta."
            case .badNpsso: "A PSN não aceitou o npsso. Entre em playstation.com e copie o valor de novo (ele expira em cerca de 2 meses)."
            }
        }
    }

    /// Takes the full redirect URL the browser lands on after login and returns the base64 account ID.
    static func accountID(fromRedirect pasted: String) async throws -> String {
        try await login(fromRedirect: pasted).accountIDBase64
    }

    /// Exchanges a refresh token for a new access token (PSN access tokens last about an hour).
    static func refresh(_ refreshToken: String, viaV3: Bool) async throws -> (access: String, refresh: String, expires: Date) {
        let json = try await tokenRequest(viaV3: viaV3, [
            .init(name: "grant_type", value: "refresh_token"),
            .init(name: "refresh_token", value: refreshToken),
            .init(name: "scope", value: scope),
            .init(name: "redirect_uri", value: redirect),
        ])
        guard let access = json["access_token"] as? String else { throw Failure.noToken }
        let expiresIn = json["expires_in"] as? Double ?? 3600
        return (access, json["refresh_token"] as? String ?? refreshToken, Date().addingTimeInterval(expiresIn))
    }

    static var basicAuthHeader: String { basicAuth }

    private static var basicAuth: String { "Basic " + Data("\(clientID):\(clientSecret)".utf8).base64EncodedString() }

    /// Asks the endpoint that issued the code (or refresh token) first, then the other one.
    private static func tokenRequest(viaV3: Bool, _ items: [URLQueryItem]) async throws -> [String: Any] {
        let urls = viaV3 ? [tokenURLv3, tokenURL] : [tokenURL, tokenURLv3]
        var last: [String: Any] = [:]
        for url in urls {
            let json = try await tokenRequest(at: url, items)
            if json["access_token"] is String { return json }
            SessionLog.shared.write("PSN: token recusado em \(url == tokenURLv3 ? "v3" : "2.0") (\(json["error"] as? String ?? "sem resposta"))")
            last = json
        }
        return last
    }

    private static func tokenRequest(at url: URL, _ items: [URLQueryItem]) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(basicAuth, forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = items
        req.httpBody = body.percentEncodedQuery?.data(using: .utf8)
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    /// Login with the "npsso" cookie instead of the login page: while signed in at playstation.com,
    /// https://ca.account.sony.com/api/v1/ssocookie shows it. Sony answers the authorize request
    /// with a redirect carrying the same code the login page would give.
    static func login(npsso: String) async throws -> PSNTokens {
        guard let value = npssoValue(npsso) else { throw Failure.badNpsso }
        var c = URLComponents(string: "https://ca.account.sony.com/api/authz/v3/oauth/authorize")!
        c.queryItems = [
            .init(name: "access_type", value: "offline"),
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: scope),
        ]
        var req = URLRequest(url: c.url!)
        req.setValue("npsso=\(value)", forHTTPHeaderField: "Cookie")
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        let (_, response) = try await session.data(for: req)
        guard let location = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"),
              location.contains("code=") else { throw Failure.badNpsso }
        return try await login(fromRedirect: location, viaV3: true)
    }

    /// The token from what was pasted: the bare value or the page's whole `{"npsso":"…"}` line.
    static func npssoValue(_ pasted: String) -> String? {
        let text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = text.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let value = json["npsso"] as? String, !value.isEmpty { return value }
        let bare = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"{} "))
        return bare.isEmpty || bare.contains(":") ? nil : bare
    }

    /// Keeps the redirect so its Location (with the code) can be read.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    /// Full login: account ID plus the tokens needed for internet play.
    static func login(fromRedirect pasted: String, viaV3: Bool = false) async throws -> PSNTokens {
        guard let comps = URLComponents(string: pasted.trimmingCharacters(in: .whitespacesAndNewlines)),
              let code = comps.queryItems?.first(where: { $0.name == "code" })?.value else {
            throw Failure.badRedirect
        }
        let json = try await tokenRequest(viaV3: viaV3, [
            .init(name: "grant_type", value: "authorization_code"),
            .init(name: "code", value: code),
            .init(name: "scope", value: scope),
            .init(name: "redirect_uri", value: redirect),
        ])
        guard let token = json["access_token"] as? String else { throw Failure.noToken }
        let refreshToken = json["refresh_token"] as? String ?? ""
        let expires = Date().addingTimeInterval(json["expires_in"] as? Double ?? 3600)

        var info = URLRequest(url: tokenURL.appendingPathComponent(token))
        info.setValue(basicAuth, forHTTPHeaderField: "Authorization")
        let (infoData, _) = try await URLSession.shared.data(for: info)
        guard let infoJSON = try JSONSerialization.jsonObject(with: infoData) as? [String: Any],
              let userIDString = infoJSON["user_id"] as? String,
              let userID = UInt64(userIDString) else { throw Failure.noUserID }

        var le = userID.littleEndian
        let accountID = withUnsafeBytes(of: &le) { Data($0) }.base64EncodedString()
        SessionLog.shared.write("PSN conectada (Remote Play pela internet, login \(viaV3 ? "v3 pelo npsso" : "2.0 do Remote Play"))")
        return PSNTokens(access: token, refresh: refreshToken, expires: expires, accountIDBase64: accountID, v3: viaV3)
    }
}
