import Foundation

/// A second, optional PSN login with the PlayStation app's client, only for reading what the
/// account is playing (presence) and the catalog. The Remote Play login cannot read presence
/// (PSN answers 403), and the PS5 no longer tells the LAN which game is open. It starts from the
/// "npsso" cookie, like the open psn-api library does, and is kept in the Keychain.
enum PSNAppLogin {
    static let clientID = "09515159-7237-4370-9b40-3806e67c0891"
    static let basicAuth = "Basic MDk1MTUxNTktNzIzNy00MzcwLTliNDAtMzgwNmU2N2MwODkxOnVjUGprYTV0bnRCMktxc1A="
    static let redirect = "com.scee.psxandroid.scecompcall://redirect"
    static let scope = "psn:mobile.v2.core psn:clientapp"
    static let tokenURL = URL(string: "https://ca.account.sony.com/api/authz/v3/oauth/token")!

    struct Tokens: Codable, Equatable {
        var access: String
        var refresh: String
        var expires: Date
    }

    enum Failure: LocalizedError {
        case badNpsso, noToken
        var errorDescription: String? {
            switch self {
            case .badNpsso: "A PSN não aceitou o npsso. Entre em playstation.com e copie o valor de novo."
            case .noToken: "A PSN não devolveu o acesso."
            }
        }
    }

    static func login(npsso pasted: String) async throws -> Tokens {
        guard let npsso = PSNAccount.npssoValue(pasted) else { throw Failure.badNpsso }
        var c = URLComponents(string: "https://ca.account.sony.com/api/authz/v3/oauth/authorize")!
        c.queryItems = [
            .init(name: "access_type", value: "offline"), .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirect), .init(name: "response_type", value: "code"),
            .init(name: "scope", value: scope),
        ]
        var req = URLRequest(url: c.url!)
        req.setValue("npsso=\(npsso)", forHTTPHeaderField: "Cookie")
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        let (_, response) = try await session.data(for: req)
        guard let location = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"),
              let code = URLComponents(string: location)?.queryItems?.first(where: { $0.name == "code" })?.value
        else { throw Failure.badNpsso }
        return try await token([.init(name: "code", value: code), .init(name: "redirect_uri", value: redirect),
                                .init(name: "grant_type", value: "authorization_code"), .init(name: "token_format", value: "jwt")])
    }

    static func refresh(_ t: Tokens) async throws -> Tokens {
        try await token([.init(name: "refresh_token", value: t.refresh), .init(name: "grant_type", value: "refresh_token"),
                         .init(name: "scope", value: scope), .init(name: "token_format", value: "jwt")])
    }

    private static func token(_ items: [URLQueryItem]) async throws -> Tokens {
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue(basicAuth, forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = items
        req.httpBody = body.percentEncodedQuery?.data(using: .utf8)
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String else { throw Failure.noToken }
        return Tokens(access: access, refresh: json["refresh_token"] as? String ?? "",
                      expires: Date().addingTimeInterval(json["expires_in"] as? Double ?? 3600))
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}

/// Keeps the PlayStation-app login in the Keychain and hands out fresh access tokens.
@MainActor
final class PSNAppSession: ObservableObject {
    @Published private(set) var tokens: PSNAppLogin.Tokens?
    /// PSN refused the stored login: it asks to sign in again.
    @Published private(set) var expired = false
    var isConnected: Bool { tokens != nil && !expired }

    init() {
        if let data = Keychain.load(account: "app-tokens") {
            tokens = try? JSONDecoder().decode(PSNAppLogin.Tokens.self, from: data)
        }
    }

    func connect(npsso: String) async throws {
        store(try await PSNAppLogin.login(npsso: npsso))
    }

    func disconnect() {
        tokens = nil
        Keychain.delete(account: "app-tokens")
    }

    func validToken() async throws -> String {
        guard var t = tokens else { throw PSNAppLogin.Failure.noToken }
        if t.expires.timeIntervalSinceNow > 300 { return t.access }
        t = try await PSNAppLogin.refresh(t)
        store(t)
        return t.access
    }

    private func store(_ t: PSNAppLogin.Tokens) {
        tokens = t
        if let data = try? JSONEncoder().encode(t) { Keychain.save(data, account: "app-tokens") }
    }
}
