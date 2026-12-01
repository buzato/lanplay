import SwiftUI

/// The games the PSN account has played (PlayStation app login), like the Windows library:
/// cover, platform, time played; "Jogar" connects to a console of that kind.
enum PSNLibrary {
    struct Game: Identifiable, Hashable {
        let titleID, name, platform: String
        let imageURL: URL?
        let lastPlayed: Date?
        let minutesPlayed: Int
        var id: String { titleID }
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

struct LibrarySheet: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var onPlay: (Console, PSNLibrary.Game) -> Void

    @State private var games: [PSNLibrary.Game] = []
    @State private var loading = false
    @State private var error: String?
    @State private var filter = "Todos"
    @State private var signingIn = false
    @EnvironmentObject var psn: PSNSession

    private var shown: [PSNLibrary.Game] { filter == "Todos" ? games : games.filter { $0.platform == filter } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Biblioteca").font(.title2.bold())
                Spacer()
                Picker("", selection: $filter) {
                    ForEach(["Todos", "PS5", "PS4"], id: \.self) { Text($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Button("Atualizar") { Task { await reload() } }.disabled(loading)
                Button("Fechar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if !model.psnApp.isConnected {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Entre na PSN para ver os seus jogos.").foregroundStyle(.secondary)
                    Button("Entrar na PSN…") { signingIn = true }
                }
                Spacer()
            } else if loading && games.isEmpty {
                ProgressView("Carregando os seus jogos…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if let error { Text(error).foregroundStyle(.red).font(.callout) }
                Text("Clicar num jogo abre ele no PS5 (pela PSN, mesmo em repouso) e já conecta. No PS4, só conecta.")
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 16)], spacing: 18) {
                        ForEach(shown) { game in tile(game) }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(20)
        .frame(width: 980, height: 760)
        .task { await reload() }
        .sheet(isPresented: $signingIn, onDismiss: { Task { await reload() } }) {
            SonyLoginSheet().environmentObject(psn).environmentObject(store).environmentObject(model)
        }
    }

    private func tile(_ game: PSNLibrary.Game) -> some View {
        let open = model.presence.map { normalized($0.titleID) == normalized(game.titleID) } ?? false
        return Button {
            guard let console = store.consoles.first(where: { $0.ps5 == (game.platform == "PS5") }) ?? store.consoles.first else {
                error = "Pareie um console primeiro."
                return
            }
            dismiss()
            onPlay(console, game)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topLeading) {
                    AsyncImage(url: game.imageURL) { image in
                        image.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: {
                        RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06))
                    }
                    .frame(width: 160, height: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    if open {
                        Text("Aberto agora").font(.caption.bold())
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.green.opacity(0.85), in: Capsule())
                            .padding(8)
                    }
                }
                Text(game.name).font(.callout.weight(.semibold)).lineLimit(2).frame(width: 160, alignment: .leading)
                Text("\(game.platform) · \(game.minutesPlayed >= 60 ? "\(game.minutesPlayed / 60) h" : "\(game.minutesPlayed) min")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help(game.titleID)
    }

    private func normalized(_ id: String) -> String {
        let up = id.uppercased()
        return up.contains("_") ? up : up + "_00"
    }

    private func reload() async {
        guard model.psnApp.isConnected, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            games = try await PSNLibrary.load(token: try await model.psnApp.validToken())
            error = nil
            SessionLog.shared.write("Biblioteca PSN: \(games.count) jogos")
        } catch {
            self.error = "A PSN não devolveu a lista de jogos (\(error.localizedDescription))."
        }
    }
}
