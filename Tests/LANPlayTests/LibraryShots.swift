import SwiftUI
import Testing
@testable import LANPlay

/// The Biblioteca drawn with ready data, to look at it (see Shots).
@MainActor @Suite struct LibraryShots {
    static let titles: [(String, String, Int, String)] = [
        ("PPSA01547", "Grand Theft Auto VI", 16, "PS5"), ("PPSA05030", "Ghost of Tsushima", 41, "PS5"),
        ("PPSA08329", "God of War Ragnarök", 38, "PS5"), ("PPSA34970", "Hollow Knight", 22, "PS5"),
        ("PPSA03396", "The Last of Us Part I", 19, "PS5"), ("PPSA01748", "Guardiões da Galáxia", 9, "PS5"),
        ("CUSA10237", "Horizon Zero Dawn", 33, "PS4"), ("PPSA01411", "Spider-Man: Miles Morales", 12, "PS5"),
        ("PPSA24662", "F1 25", 7, "PS5"), ("PPSA14251", "Mafia: The Old Country", 14, "PS5"),
        ("CUSA03041", "Red Dead Redemption 2", 58, "PS4"), ("PPSA02342", "It Takes Two", 11, "PS5"),
        ("PPSA01473", "Ratchet & Clank", 8, "PS5"), ("PPSA01325", "Astro's Playroom", 5, "PS5"),
        ("PPSA16263", "V Rising", 27, "PS5"), ("PPSA01593", "Hogwarts Legacy", 31, "PS5"),
        ("CUSA31992", "Lake", 0, "PS4"), ("PPSA04930", "SnowRunner", 0, "PS5"),
        ("PPSA99999", "Um jogo sem capa e de nome bem comprido para cortar", 0, "PS5"),
    ]

    @Test func pages() async throws {
        guard Shots.folder != nil else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lanplay-shots-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let art = GameArt(cacheDir: folder.appendingPathComponent("covers"))
        for (id, _, _, _) in Self.titles { art.seedThumbnail(Shots.cover(id), for: id) }
        let games = Self.titles.enumerated().map { i, t in
            PSNLibrary.Game(titleID: t.0 + "_00", name: t.1, platform: t.3, imageURL: nil,
                            lastPlayed: t.2 > 0 ? Date(timeIntervalSince1970: Double(1000 - i)) : nil, minutesPlayed: t.2 * 60)
        }
        let back = Shots.cover("PPSA01547")

        func shot(_ name: String, width: CGFloat = 1280, height: CGFloat = 800, games shown: [PSNLibrary.Game],
                  loading: Bool = false, error: String? = nil, signedIn: Bool = true, expired: Bool = false,
                  pad: Bool = false, filter: LibraryFilter = .all, search: String = "") async throws {
            let library = GameLibrary(folder: folder.appendingPathComponent(name))
            library.seed(shown, favorites: ["PPSA08329"], loading: loading, error: error)
            let nav = HomeNav()
            nav.tab = .library
            nav.usingPad = pad
            try await Shots.save("biblioteca-" + name, width: width, height: height, ZStack(alignment: .top) {
                LookBackdrop(art: back, strength: 0.25)
                LibraryPage(library: library, signedIn: signedIn, expired: expired, openTitleID: "PPSA01547_00",
                            onPlay: { _ in }, onSignIn: {}, art: art, filter: filter, search: search)
                    .padding(.top, 70)
            }.environment(\.look, back.map(LookPalette.from) ?? .own).environmentObject(nav))
        }

        try await shot("cheia-1000", width: 1000, height: 720, games: games, pad: true)
        try await shot("cheia-1280", games: games)
        try await shot("cheia-1728", width: 1728, height: 1080, games: games, pad: true)
        try await shot("filtrada", games: games, filter: .ps4)
        try await shot("sem-resultado", width: 1000, height: 720, games: games, search: "zzz")
        try await shot("sem-login", games: [], signedIn: false)
        try await shot("sem-login-com-lista", width: 1000, height: 720, games: games, signedIn: false)
        try await shot("vencida", games: [], signedIn: false, expired: true)
        try await shot("vencida-com-lista", width: 1000, height: 720, games: games, signedIn: false, expired: true, pad: true)
        try await shot("erro", games: games, error: "A PSN não devolveu a lista de jogos (HTTP 503).")
        try await shot("carregando", games: [], loading: true)
    }
}
