import AppIntents
import Foundation

/// Hands Shortcuts / Siri actions to the app. They become the same `lanplay://` links the app
/// already understands, so there is one way in for links, Shortcuts, Siri and widgets.
@MainActor
enum IntentRouter {
    /// Set by the app model once it is ready; actions that arrive earlier wait in `pending`.
    static var handler: ((URL) -> Void)? {
        didSet { if let handler { pending.forEach(handler); pending = [] } }
    }
    private static var pending: [URL] = []

    static func send(_ action: String, console: String? = nil) {
        var c = URLComponents()
        c.scheme = "lanplay"
        c.host = action
        if let console, !console.isEmpty { c.queryItems = [URLQueryItem(name: "console", value: console)] }
        if let url = c.url { deliver(url) }
    }

    /// Hands a link to the app now, or once it is ready.
    static func deliver(_ url: URL) {
        if let handler { handler(url) } else { pending.append(url) }
    }
}

struct PlayIntent: AppIntent {
    static let title: LocalizedStringResource = "Jogar no PlayStation"
    static let description = IntentDescription("Acorda o console se estiver em repouso e começa a jogar.")
    static let openAppWhenRun = true
    @Parameter(title: "Console", description: "Nome do console; vazio usa o favorito.")
    var console: String?

    @MainActor func perform() async throws -> some IntentResult {
        IntentRouter.send("conectar", console: console)
        return .result()
    }
}

struct WakeIntent: AppIntent {
    static let title: LocalizedStringResource = "Acordar o PlayStation"
    static let description = IntentDescription("Liga o console que está em repouso, sem começar a jogar.")
    @Parameter(title: "Console") var console: String?

    @MainActor func perform() async throws -> some IntentResult {
        IntentRouter.send("acordar", console: console)
        return .result()
    }
}

struct RestIntent: AppIntent {
    static let title: LocalizedStringResource = "Pôr o PlayStation em repouso"
    static let description = IntentDescription("Coloca o console em modo de repouso.")
    @Parameter(title: "Console") var console: String?

    @MainActor func perform() async throws -> some IntentResult {
        IntentRouter.send("repouso", console: console)
        return .result()
    }
}

struct LeaveIntent: AppIntent {
    static let title: LocalizedStringResource = "Sair do jogo"
    static let description = IntentDescription("Encerra a sessão do LANPlay.")
    @MainActor func perform() async throws -> some IntentResult {
        IntentRouter.send("sair")
        return .result()
    }
}

struct ClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Salvar clipe do jogo"
    static let description = IntentDescription("Salva os últimos 30 segundos do jogo.")
    @MainActor func perform() async throws -> some IntentResult {
        IntentRouter.send("clipe")
        return .result()
    }
}

struct ScreenshotIntent: AppIntent {
    static let title: LocalizedStringResource = "Capturar a tela do jogo"
    static let description = IntentDescription("Salva uma imagem do jogo.")
    @MainActor func perform() async throws -> some IntentResult {
        IntentRouter.send("captura")
        return .result()
    }
}

/// Phrases Siri and Spotlight know without setting anything up.
struct LANPlayShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayIntent(), phrases: ["Jogar no \(.applicationName)", "Abrir o PlayStation no \(.applicationName)"],
                    shortTitle: "Jogar", systemImageName: "play.fill")
        AppShortcut(intent: WakeIntent(), phrases: ["Acordar o PlayStation com o \(.applicationName)"],
                    shortTitle: "Acordar", systemImageName: "power")
        AppShortcut(intent: RestIntent(), phrases: ["Pôr o PlayStation em repouso com o \(.applicationName)"],
                    shortTitle: "Repouso", systemImageName: "moon")
        AppShortcut(intent: ClipIntent(), phrases: ["Salvar clipe no \(.applicationName)"],
                    shortTitle: "Clipe", systemImageName: "film")
    }
}
