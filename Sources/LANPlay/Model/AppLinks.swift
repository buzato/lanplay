import Foundation

/// `lanplay://` links, for the Shortcuts app ("Abrir URLs"), Siri (by the shortcut's name),
/// the Terminal (`open lanplay://…`) or a Stream Deck button.
///
///     lanplay://conectar[?console=Nome]   wake if needed and play
///     lanplay://acordar[?console=Nome]    wake only
///     lanplay://repouso[?console=Nome]    put the console in rest mode
///     lanplay://controle[?console=Nome]   connect as a controller only (no video)
///     lanplay://voz[?console=Nome]        voice chat only
///     lanplay://sair                      end the session
///     lanplay://clipe                     save the last 30 s
///     lanplay://captura                   screenshot
///
/// Without `console`, the favourite (the one set to connect on launch) or the first paired one.
enum AppLink: Equatable {
    case connect(String?), wake(String?), rest(String?), controller(String?), voice(String?)
    case leave, clip, screenshot, open

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "lanplay" else { return nil }
        let action = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        let console = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "console" }?.value
        switch action {
        case "conectar", "connect", "jogar", "play": self = .connect(console)
        case "acordar", "wake": self = .wake(console)
        case "repouso", "rest", "dormir", "sleep": self = .rest(console)
        case "controle", "controller": self = .controller(console)
        case "voz", "voice": self = .voice(console)
        case "sair", "leave", "disconnect": self = .leave
        case "clipe", "clip": self = .clip
        case "captura", "screenshot": self = .screenshot
        case "abrir", "open": self = .open
        default: return nil
        }
    }

    /// Picks the console a link means: by name (case and accents ignored), else the favourite, else the first.
    static func console(named name: String?, in consoles: [Console], favourite: UUID?) -> Console? {
        if let name, !name.isEmpty {
            return consoles.first { $0.nickname.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        }
        return consoles.first { $0.id == favourite } ?? consoles.first
    }
}
