import Foundation
import Security
import CChiaki

/// PSN tokens for internet play, kept in the login Keychain.
struct PSNTokens: Codable, Equatable {
    var access: String
    var refresh: String
    var expires: Date
    var accountIDBase64: String
    /// What the user calls this account ("Eu", "Irmão"...).
    var name: String? = nil
    /// Issued by the v3 endpoint (npsso login): refreshed there first. Missing: the 2.0 one.
    var v3: Bool? = nil
}

enum Keychain {
    static let service = "dev.buzato.lanplay.psn"

    static func save(_ data: Data, account: String) {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData] = data
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load(account: String) -> Data? {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
                                      kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var out: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    static func delete(account: String) {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] as CFDictionary)
    }
}

/// Logged-in PSN accounts used to reach consoles away from home; one is active at a time.
@MainActor
final class PSNSession: ObservableObject {
    @Published private(set) var accounts: [PSNTokens] = []
    @Published var activeIndex = 0 { didSet { persist() } }
    var tokens: PSNTokens? { accounts.indices.contains(activeIndex) ? accounts[activeIndex] : nil }
    var isLoggedIn: Bool { tokens != nil }

    static func label(_ t: PSNTokens, index: Int) -> String { t.name ?? "Conta \(index + 1)" }

    enum Failure: LocalizedError {
        case notLoggedIn, refreshFailed, listFailed, consoleNotFound(String)
        var errorDescription: String? {
            switch self {
            case .notLoggedIn: "Entre na PSN em \"Jogar fora de casa\" para conectar pela internet."
            case .refreshFailed: "A sessão da PSN expirou. Entre na PSN de novo."
            case .listFailed: "Não foi possível listar os consoles da sua conta PSN."
            case .consoleNotFound(let name): "\(name) não aparece na sua conta PSN com a Reprodução Remota ligada."
            }
        }
    }

    private struct Saved: Codable { var accounts: [PSNTokens]; var active: Int }

    init() {
        if let data = Keychain.load(account: "accounts"), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            accounts = saved.accounts
            activeIndex = min(saved.active, max(saved.accounts.count - 1, 0))
        } else if let data = Keychain.load(account: "tokens"), let one = try? JSONDecoder().decode(PSNTokens.self, from: data) {
            accounts = [one] // from before there were several accounts
            persist()
            Keychain.delete(account: "tokens")
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(Saved(accounts: accounts, active: activeIndex)) {
            Keychain.save(data, account: "accounts")
        }
    }

    /// Adds an account (or updates it, matched by its account ID) and makes it the active one.
    func store(_ t: PSNTokens) {
        var t = t
        if let i = accounts.firstIndex(where: { $0.accountIDBase64 == t.accountIDBase64 }) {
            t.name = t.name ?? accounts[i].name
            accounts[i] = t
            activeIndex = i
        } else {
            accounts.append(t)
            activeIndex = accounts.count - 1
        }
        persist()
    }

    /// Replaces the active account's tokens (after a refresh).
    private func update(_ t: PSNTokens) {
        guard accounts.indices.contains(activeIndex) else { return }
        accounts[activeIndex] = t
        persist()
    }

    func rename(_ index: Int, to name: String) {
        guard accounts.indices.contains(index) else { return }
        accounts[index].name = name.isEmpty ? nil : name
        persist()
    }

    /// Signs the active account out.
    func logout() {
        guard accounts.indices.contains(activeIndex) else { return }
        accounts.remove(at: activeIndex)
        activeIndex = max(0, min(activeIndex, accounts.count - 1))
        persist()
    }

    /// An access token valid for at least 5 more minutes, refreshing it when needed.
    func validAccessToken() async throws -> String {
        guard var t = tokens else { throw Failure.notLoggedIn }
        if t.expires.timeIntervalSinceNow > 300 { return t.access }
        guard let fresh = try? await PSNAccount.refresh(t.refresh, viaV3: t.v3 ?? false) else { throw Failure.refreshFailed }
        t.access = fresh.access
        t.refresh = fresh.refresh
        t.expires = fresh.expires
        update(t)
        return t.access
    }

    /// The console's PSN device id: the saved one, or found in the account's device list by name.
    func deviceID(for console: Console) async throws -> Data {
        if let duid = console.duid, duid.count == 32 { return duid }
        let token = try await validAccessToken()
        let ps5 = console.ps5
        let devices: [LPPsnDevice] = try await Task.detached {
            var buffer = [LPPsnDevice](repeating: LPPsnDevice(), count: 16)
            let n = token.withCString { lp_psn_list_devices($0, ps5, &buffer, Int32(buffer.count)) }
            guard n >= 0 else { throw Failure.listFailed }
            return Array(buffer.prefix(Int(n)))
        }.value
        let usable = devices.filter(\.remote_play_enabled)
        let named = usable.first { device in
            var d = device
            let name = withUnsafeBytes(of: &d.name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            return name.caseInsensitiveCompare(console.nickname) == .orderedSame
        }
        guard var match = named ?? (usable.count == 1 ? usable.first : nil) else {
            throw Failure.consoleNotFound(console.nickname)
        }
        return withUnsafeBytes(of: &match.duid) { Data($0) }
    }
}
