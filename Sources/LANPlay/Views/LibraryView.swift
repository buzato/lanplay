import SwiftUI

/// The chips over the grid.
enum LibraryFilter: CaseIterable {
    case all, favorites, neverOpened, ps5, ps4
    var title: String {
        switch self {
        case .all: "Todos"
        case .favorites: "Favoritos"
        case .neverOpened: "Nunca abertos"
        case .ps5: "PS5"
        case .ps4: "PS4"
        }
    }
}

enum LibrarySort: CaseIterable {
    case recent, name, mostPlayed
    var title: String {
        switch self {
        case .recent: "Recentes"
        case .name: "Nome"
        case .mostPlayed: "Mais jogados"
        }
    }

    /// The games on screen. `games` come with the last played first.
    static func shown(_ games: [PSNLibrary.Game], filter: LibraryFilter, search: String, sort: LibrarySort,
                      favorites: Set<String>) -> [PSNLibrary.Game] {
        let needle = search.trimmingCharacters(in: .whitespaces)
        let found = games.filter { g in
            let kept = switch filter {
            case .all: true
            case .favorites: favorites.contains(GameArt.normalized(g.titleID))
            case .neverOpened: !g.played
            case .ps5: g.platform == "PS5"
            case .ps4: g.platform == "PS4"
            }
            return kept && (needle.isEmpty || g.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil)
        }
        switch sort {
        case .recent: return found
        case .name: return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .mostPlayed: return found.sorted { $0.minutesPlayed > $1.minutesPlayed }
        }
    }
}

/// What the controller is on in the Biblioteca: the row at the top or a cover of the grid.
enum LibraryFocus: Hashable {
    case search, filter(LibraryFilter), sort, refresh, game(Int)

    static let top: [LibraryFocus] = [.search] + LibraryFilter.allCases.map { .filter($0) } + [.sort, .refresh]

    /// Where the d-pad goes. `filter` is the one on, where "up" from the grid lands.
    func moved(_ button: PSButton, count: Int, columns: Int, filter: LibraryFilter) -> LibraryFocus {
        guard case .game(let i) = self else {
            let at = Self.top.firstIndex(of: self) ?? 0
            return switch button {
            case .left: Self.top[max(0, at - 1)]
            case .right: Self.top[min(Self.top.count - 1, at + 1)]
            case .down: .game(0)
            default: self
            }
        }
        switch button {
        case .up: return i < columns ? .filter(filter) : .game(i - columns)
        case .down:
            if i + columns < count { return .game(i + columns) }
            return count > 0 && i / columns < (count - 1) / columns ? .game(count - 1) : self
        case .left: return i % columns > 0 ? .game(i - 1) : self
        case .right: return i % columns < columns - 1 && i + 1 < count ? .game(i + 1) : self
        default: return self
        }
    }
}

extension PSNLibrary.Game {
    /// "33 horas, PS5", "Nunca aberto, PS5".
    var libraryMeta: String {
        let time = !played ? "Nunca aberto"
            : minutesPlayed >= 60 ? "\(minutesPlayed / 60) \(minutesPlayed < 120 ? "hora" : "horas")"
            : minutesPlayed > 0 ? "\(minutesPlayed) \(minutesPlayed == 1 ? "minuto" : "minutos")" : "Já aberto"
        return "\(time), \(platform)\(plus ? ", Plus" : "")"
    }
}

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
    var art: GameArt

    @State private var filter: LibraryFilter
    @State private var search: String
    @State private var sort = LibrarySort.recent
    @State private var focus = LibraryFocus.game(0)
    @State private var press: Press?
    @FocusState private var typing: Bool

    private struct Press: Equatable {
        var count: Int
        var button: PSButton
    }

    private struct Notice {
        var text: String
        var button: String
        var action: () -> Void
    }

    static let expiredText = "A sua entrada na PSN venceu. Entre de novo para atualizar os seus jogos."

    init(library: GameLibrary, signedIn: Bool, expired: Bool = false, openTitleID: String? = nil,
         onPlay: @escaping (PSNLibrary.Game) -> Void, onSignIn: @escaping () -> Void,
         art: GameArt? = nil, filter: LibraryFilter = .all, search: String = "") {
        self.library = library
        self.signedIn = signedIn
        self.expired = expired
        self.openTitleID = openTitleID
        self.onPlay = onPlay
        self.onSignIn = onSignIn
        self.art = art ?? .shared
        _filter = State(initialValue: filter)
        _search = State(initialValue: search)
    }

    private var shown: [PSNLibrary.Game] {
        LibrarySort.shown(library.games, filter: filter, search: search, sort: sort, favorites: library.favorites)
    }

    private var online: Bool { signedIn && !expired }

    var body: some View {
        GeometryReader { geo in
            let games = shown
            let width = max(0, geo.size.width - 96), gap: CGFloat = 20
            let columns = max(1, Int((width + gap) / (164 + gap)))
            let side = ((width - gap * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
            VStack(spacing: 0) {
                header(wide: geo.size.width >= 1200)
                    .padding(.horizontal, 48).padding(.top, 8).padding(.bottom, 8)
                if !library.games.isEmpty, let notice = banner { bannerView(notice) }
                content(games, columns: columns, side: side)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                PadHints(hints: [("✕", "Abrir e jogar"), ("□", "Favorito"), ("△", "Buscar"), ("Create", "Atualizar"),
                                 ("○", "Voltar"), ("L1 R1", "Trocar de aba")])
            }
            .onChange(of: press) { _, new in
                if let new { handle(new.button, games: games, columns: columns) }
            }
        }
        .foregroundStyle(.white)
        .background {
            Button("Buscar") { typing = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true)
        }
        .onAppear {
            nav.onButton[.library] = { button in press = Press(count: (press?.count ?? 0) + 1, button: button) }
        }
        .onDisappear { nav.onButton[.library] = nil }
        .onChange(of: search) { _, _ in focus = .game(0) }
        .onChange(of: filter) { _, _ in if case .game = focus { focus = .game(0) } }
        .task(id: online) { if online { await library.load() } }
    }

    // MARK: Header

    private func header(wide: Bool) -> some View {
        let title = Text("Biblioteca").font(.system(size: 32, weight: .bold)).fixedSize().accessibilityAddTraits(.isHeader)
        let chips = HStack(spacing: 8) {
            ForEach(LibraryFilter.allCases, id: \.self) { f in
                LookChip(title: f.title, on: filter == f, focused: ringed(.filter(f))) { filter = f }
            }
        }
        return Group {
            if wide {
                HStack(spacing: 12) { title; Spacer(minLength: 8); searchField; chips; sortMenu; refreshButton }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) { title; Spacer(minLength: 8); searchField; sortMenu; refreshButton }
                    chips
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            TextField("Buscar", text: $search)
                .textFieldStyle(.plain).focused($typing)
                .onExitCommand { search = ""; typing = false }
                .accessibilityLabel("Buscar na biblioteca")
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("Limpar a busca")
            }
        }
        .font(.system(size: 14, weight: .semibold))
        .padding(.horizontal, 14).frame(width: 220, height: 34)
        .background(look.midColor.opacity(0.8), in: Capsule())
        .overlay { if typing { Capsule().stroke(look.luzColor, lineWidth: 1.5) } }
        .padRing(ringed(.search), radius: 17)
        .help("Buscar (⌘F)")
    }

    private var sortMenu: some View {
        Menu {
            Picker("Ordenar por", selection: $sort) {
                ForEach(LibrarySort.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.arrow.down")
                Text(sort.title)
            }
            .font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 14).frame(height: 34)
            .background(look.midColor.opacity(0.7), in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .padRing(ringed(.sort), radius: 17)
        .accessibilityLabel("Ordenar por \(sort.title)")
    }

    private var refreshButton: some View {
        Button(action: reload) {
            ZStack {
                if library.loading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .font(.system(size: 14, weight: .semibold))
            .frame(width: 34, height: 34)
            .background(look.midColor.opacity(0.7), in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(library.loading)
        .keyboardShortcut("r")
        .padRing(ringed(.refresh), radius: 17)
        .help("Atualizar (⌘R)")
        .accessibilityLabel("Atualizar a biblioteca")
    }

    // MARK: Content

    /// Above the covers when the list on screen cannot be brought up to date.
    private var banner: Notice? {
        if expired { return Notice(text: Self.expiredText, button: "Entrar na PSN", action: onSignIn) }
        if !signedIn { return Notice(text: "Entre na PSN para atualizar os seus jogos.", button: "Entrar na PSN", action: onSignIn) }
        if let error = library.error { return Notice(text: "Lista da última vez. \(error)", button: "Tentar de novo", action: reload) }
        return nil
    }

    /// Instead of the covers, when there is none to show.
    private var emptyNotice: Notice {
        if library.games.isEmpty {
            if expired { return Notice(text: Self.expiredText, button: "Entrar na PSN", action: onSignIn) }
            if !signedIn {
                return Notice(text: "Entre na PSN para ver aqui os jogos que você já abriu e os que comprou.",
                              button: "Entrar na PSN", action: onSignIn)
            }
            if let error = library.error { return Notice(text: error, button: "Tentar de novo", action: reload) }
            return Notice(text: "A sua biblioteca está vazia.", button: "Atualizar", action: reload)
        }
        if !search.isEmpty { return Notice(text: "Nenhum jogo encontrado para “\(search)”.", button: "Limpar a busca") { search = "" } }
        return Notice(text: "Nenhum jogo aqui.", button: "Ver todos") { filter = .all }
    }

    private func bannerView(_ notice: Notice) -> some View {
        HStack(spacing: 16) {
            Text(notice.text).font(.system(size: 14)).foregroundStyle(look.soft)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(notice.button, action: notice.action).buttonStyle(LookButtonStyle(height: 32))
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(look.midColor.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 48).padding(.bottom, 4)
    }

    @ViewBuilder private func content(_ games: [PSNLibrary.Game], columns: Int, side: CGFloat) -> some View {
        if library.games.isEmpty, library.loading {
            ProgressView("Carregando os seus jogos…")
        } else if games.isEmpty {
            let notice = emptyNotice
            VStack(spacing: 20) {
                Text(notice.text).font(.system(size: 18)).foregroundStyle(look.soft)
                    .multilineTextAlignment(.center).frame(maxWidth: 560)
                Button(notice.button, action: notice.action)
                    .buttonStyle(LookButtonStyle(primary: true, focused: gameRing != nil))
            }
            .padding(48)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 20), count: columns), spacing: 22) {
                        ForEach(Array(games.enumerated()), id: \.element.id) { index, game in
                            LibraryTile(art: art, game: game, side: side, favorite: library.isFavorite(game.titleID),
                                        open: isOpen(game), focused: gameRing.map { min($0, games.count - 1) } == index,
                                        onPlay: { onPlay(game) }, onFavorite: { library.toggleFavorite(game.titleID) })
                        }
                    }
                    .padding(.horizontal, 48).padding(.vertical, 12)
                }
                .onChange(of: focus) { _, new in
                    if case .game(let i) = new, games.indices.contains(i) { proxy.scrollTo(games[i].id) }
                }
            }
        }
    }

    private func isOpen(_ game: PSNLibrary.Game) -> Bool {
        openTitleID.map { GameArt.normalized($0) == GameArt.normalized(game.titleID) } ?? false
    }

    // MARK: Controller

    private func ringed(_ item: LibraryFocus) -> Bool { nav.usingPad && focus == item }

    private var gameRing: Int? {
        guard nav.usingPad, case .game(let i) = focus else { return nil }
        return i
    }

    private func reload() {
        guard online else { return onSignIn() }
        Task { await library.load(force: true) }
    }

    private func handle(_ button: PSButton, games: [PSNLibrary.Game], columns: Int) {
        // The search field never holds the controller.
        if typing {
            typing = false
            if button == .circle || button == .triangle { return }
        }
        var at = focus
        if case .game(let i) = at { at = .game(max(0, min(i, games.count - 1))) }
        switch button {
        case .up, .down, .left, .right:
            focus = at.moved(button, count: games.count, columns: columns, filter: filter)
        case .cross:
            switch at {
            case .search: typing = true
            case .filter(let f): filter = f
            case .sort: sort = LibrarySort.allCases[((LibrarySort.allCases.firstIndex(of: sort) ?? 0) + 1) % LibrarySort.allCases.count]
            case .refresh: reload()
            case .game(let i):
                if games.indices.contains(i) { onPlay(games[i]) } else if !(library.games.isEmpty && library.loading) { emptyNotice.action() }
            }
        case .square:
            if case .game(let i) = at, games.indices.contains(i) { library.toggleFavorite(games[i].titleID) }
        case .triangle:
            focus = .search
            typing = true
        case .create: reload()
        case .circle: nav.tab = .play
        default: break
        }
    }
}

/// A cover of the grid, with the name, the time played and the favourite star.
private struct LibraryTile: View {
    @ObservedObject var art: GameArt
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let game: PSNLibrary.Game
    let side: CGFloat
    let favorite, open, focused: Bool
    let onPlay, onFavorite: () -> Void
    @State private var hover = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onPlay) {
                VStack(alignment: .leading, spacing: 3) {
                    CoverTile(image: art.thumbnail(for: game.titleID, hint: game.imageURL), name: game.name, size: side)
                        .overlay(alignment: .topLeading) {
                            if open {
                                Text("Aberto agora").font(.system(size: 12, weight: .bold)).foregroundStyle(LookPalette.ink)
                                    .padding(.horizontal, 10).padding(.vertical, 4)
                                    .background(look.luzColor, in: Capsule()).padding(8)
                            }
                        }
                        .brightness(hover ? 0.08 : 0)
                        .padRing(focused, radius: 12)
                        .padding(.bottom, 7)
                    Text(game.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(game.libraryMeta).font(.system(size: 13)).foregroundStyle(look.soft).lineLimit(1)
                }
                .frame(width: side, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("\(game.name)\n\(game.platform == "PS5" ? "Abre no PS5 pela PSN, mesmo em repouso, e conecta" : "Conecta ao PS4")")
            .accessibilityLabel("\(game.name), \(game.libraryMeta)\(open ? ", aberto agora" : "")\(favorite ? ", favorito" : "")")
            .accessibilityAction(named: favorite ? "Tirar dos favoritos" : "Adicionar aos favoritos", onFavorite)
            if favorite || hover || focused {
                Button(action: onFavorite) {
                    Image(systemName: favorite ? "star.fill" : "star")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(favorite ? look.luzColor : .white)
                        .frame(width: 30, height: 30)
                        .background(look.baseColor.opacity(0.85), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(8)
                .accessibilityLabel(favorite ? "Tirar \(game.name) dos favoritos" : "Favoritar \(game.name)")
            }
        }
        .scaleEffect(focused && !reduceMotion ? 1.03 : 1)
        .onHover { hover = $0 }
        .contextMenu {
            Button("Abrir e jogar", action: onPlay)
            Button(favorite ? "Tirar dos favoritos" : "Adicionar aos favoritos", action: onFavorite)
        }
    }
}

// Goes away at the merge: only the old HomeView still opens it.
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
