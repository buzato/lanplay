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
        case badNpsso, noToken, expiredLogin
        /// The token endpoint said no: HTTP status and OAuth "error".
        case refused(status: Int, code: String)
        var errorDescription: String? {
            switch self {
            case .badNpsso: "A PSN não aceitou o npsso. Entre em playstation.com e copie o valor de novo."
            case .noToken, .refused: "A PSN não devolveu o acesso."
            case .expiredLogin: "A sua entrada na PSN venceu. Entre de novo."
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
        let (data, response) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let access = json["access_token"] as? String else {
            throw Failure.refused(status: (response as? HTTPURLResponse)?.statusCode ?? 0,
                                  code: String((json["error"] as? String ?? "").prefix(40)))
        }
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
    /// After signing in or out.
    var onAccountChange: (() -> Void)?

    private let signIn: (String) async throws -> PSNAppLogin.Tokens
    private let renew: (PSNAppLogin.Tokens) async throws -> PSNAppLogin.Tokens
    private let save: (Data) -> Void
    private let forget: () -> Void
    private let log: (String) -> Void
    /// The renewal under way, shared by everyone asking: PSN may change the refresh token each time.
    private var renewing: Task<String, Error>?
    /// Changes with every sign in or out; a renewal of an older one is thrown away.
    private var generation = 0

    /// The parameters exist for the tests (no Keychain, no network).
    init(load: () -> Data? = { Keychain.load(account: "app-tokens") },
         save: @escaping (Data) -> Void = { Keychain.save($0, account: "app-tokens") },
         forget: @escaping () -> Void = { Keychain.delete(account: "app-tokens") },
         signIn: @escaping (String) async throws -> PSNAppLogin.Tokens = { try await PSNAppLogin.login(npsso: $0) },
         renew: @escaping (PSNAppLogin.Tokens) async throws -> PSNAppLogin.Tokens = { try await PSNAppLogin.refresh($0) },
         log: @escaping (String) -> Void = { SessionLog.shared.write($0) }) {
        self.save = save
        self.forget = forget
        self.signIn = signIn
        self.renew = renew
        self.log = log
        if let data = load() { tokens = try? JSONDecoder().decode(PSNAppLogin.Tokens.self, from: data) }
    }

    func connect(npsso: String) async throws {
        let new = try await signIn(npsso)
        newLogin()
        store(new)
        onAccountChange?()
    }

    func disconnect() {
        newLogin()
        tokens = nil
        forget()
        onAccountChange?()
    }

    private func newLogin() {
        generation += 1
        renewing = nil
        expired = false
    }

    func validToken() async throws -> String {
        guard let old = tokens else { throw PSNAppLogin.Failure.noToken }
        if expired { throw PSNAppLogin.Failure.expiredLogin }
        if old.expires.timeIntervalSinceNow > 300 { return old.access }
        if let renewing { return try await renewing.value }
        let started = generation
        let task = Task { () throws -> String in
            do {
                var new = try await renew(old)
                // Signed out or in again meanwhile: answer with the login there is now.
                guard started == generation else { return try await validToken() }
                renewing = nil
                if new.refresh.isEmpty { new.refresh = old.refresh }
                store(new)
                return new.access
            } catch {
                guard started == generation else { return try await validToken() }
                renewing = nil
                if case PSNAppLogin.Failure.refused(let status, let code) = error {
                    log("PSN: o acesso não foi renovado (HTTP \(status), \(code))")
                    if code == "invalid_grant", status == 400 || status == 401 { expired = true }
                } else {
                    log("PSN: o acesso não foi renovado (HTTP 0, rede \((error as? URLError)?.code.rawValue ?? 0))")
                }
                throw error
            }
        }
        renewing = task
        return try await task.value
    }

    private func store(_ t: PSNAppLogin.Tokens) {
        tokens = t
        if let data = try? JSONEncoder().encode(t) { save(data) }
    }
}
