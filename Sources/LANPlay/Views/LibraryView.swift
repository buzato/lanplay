import SwiftUI

/// Biblioteca: every game of the account, with search and filters. The shell draws the background.
struct LibraryPage: View {
    @ObservedObject var library: GameLibrary
    @EnvironmentObject private var nav: HomeNav
    @Environment(\.look) private var look
    var signedIn: Bool
    /// PSN no longer accepts the stored login.
    var expired = false
    /// The game open on a console now.
    var openTitleID: String?
    var onPlay: (PSNLibrary.Game) -> Void
    var onSignIn: () -> Void

    var body: some View { Text("Biblioteca") }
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
