import Foundation
import Testing
@testable import LANPlay

private func game(_ id: String, _ name: String, _ platform: String = "PS5", minutes: Int = 0,
                  last: TimeInterval? = nil, owned: Bool = false) -> PSNLibrary.Game {
    PSNLibrary.Game(titleID: id, name: name, platform: platform, imageURL: nil,
                    lastPlayed: last.map { Date(timeIntervalSince1970: $0) }, minutesPlayed: minutes, owned: owned)
}

private func tempFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("lanplay-test-\(UUID().uuidString)", isDirectory: true)
}

/// Holds a call until the test answers it.
@MainActor private final class Gate<T: Sendable> {
    var waiting: [CheckedContinuation<T, Error>] = []
    var calls = 0

    func wait() async throws -> T {
        calls += 1
        return try await withCheckedThrowingContinuation { waiting.append($0) }
    }

    func arrived(_ n: Int = 1) async { while waiting.count < n { await Task.yield() } }
    func answer(_ result: Result<T, Error>) { waiting.removeFirst().resume(with: result) }
}

@Suite struct LibraryDataTests {
    @Test func readsPlayedAndPurchased() throws {
        let played = Data(#"{"titles":[{"titleId":"PPSA1_00","name":"A","localizedName":"Á","category":"ps5_native_game","lastPlayedDateTime":"2026-01-02T03:04:05.000Z","playDuration":"PT2H5M"},{"name":"no id"}]}"#.utf8)
        let page = try PSNLibrary.parsePlayed(played)
        #expect(page.count == 2 && page.games.count == 1)
        #expect(page.games[0].name == "Á" && page.games[0].minutesPlayed == 125 && page.games[0].platform == "PS5")

        let bought = Data(#"{"data":{"purchasedTitlesRetrieve":{"games":[{"titleId":"PPSA1_00","name":"A","membership":"PS_PLUS"},{"titleId":"CUSA2_00","name":"B","platform":"ps4","image":{"url":"https://img/b.png"}},{"name":""},null]}}}"#.utf8)
        let list = try #require(PSNLibrary.parsePurchased(bought))
        #expect(list.count == 4 && list.games.count == 2)
        var games = page.games
        PSNLibrary.merge(purchased: list.games + list.games, into: &games)
        #expect(games.map(\.titleID) == ["PPSA1_00", "CUSA2_00"])
        #expect(games[0].owned && games[0].plus && games[0].played)
        #expect(games[1].platform == "PS4" && !games[1].played && games[1].imageURL?.lastPathComponent == "b.png")

        #expect(PSNLibrary.parsePurchased(Data(#"{"errors":[{}]}"#.utf8)) == nil)
    }

    @Test func oneCardPerGame() {
        func ids(_ games: [PSNLibrary.Game], keepBoth: Bool = false) -> [String] {
            PSNLibrary.oneEdition(games, keepBoth: keepBoth).map(\.titleID)
        }
        #expect(PSNLibrary.nameKey("God of War Ragnarök™") == PSNLibrary.nameKey("GOD OF WAR: RAGNAROK"))
        // Never opened: the PS5 edition.
        #expect(ids([game("c", "Jogo X", "PS4"), game("p", "Jogo X")]) == ["p"])
        // The opened one wins, whatever the console.
        #expect(ids([game("p", "Jogo X"), game("c", "Jogo X®", "PS4", minutes: 5)]) == ["c"])
        // What was played always stays.
        #expect(ids([game("p", "Jogo X", minutes: 1), game("c", "Jogo X", "PS4", last: 10)]) == ["p", "c"])
        // Names without latin letters are never joined.
        #expect(ids([game("p", "龍が如く 7"), game("c", "人喰いの大鷲 7", "PS4")]) == ["p", "c"])
        // With a PS4 paired nothing is joined.
        #expect(ids([game("c", "Jogo X", "PS4"), game("p", "Jogo X")], keepBoth: true) == ["c", "p"])
    }

    @Test func filtersSearchAndSort() {
        let games = [game("A", "Ragnarök", minutes: 10), game("B", "Zelda", "PS4", minutes: 90), game("C", "Astro")]
        func ids(_ filter: LibraryFilter = .all, _ search: String = "", _ sort: LibrarySort = .recent) -> [String] {
            LibrarySort.shown(games, filter: filter, search: search, sort: sort, favorites: ["B_00"]).map(\.titleID)
        }
        #expect(ids() == ["A", "B", "C"])
        #expect(ids(.favorites) == ["B"])
        #expect(ids(.neverOpened) == ["C"])
        #expect(ids(.ps4) == ["B"])
        #expect(ids(.all, "ragnarok") == ["A"])
        #expect(ids(.all, "", .name) == ["C", "A", "B"])
        #expect(ids(.all, "", .mostPlayed) == ["B", "A", "C"])
        #expect(games.map(\.libraryMeta) == ["10 minutos, PS5", "1 hora, PS4", "Nunca aberto, PS5"])
    }

    @Test func padMovesOverTheGrid() {
        func go(_ from: LibraryFocus, _ b: PSButton) -> LibraryFocus { from.moved(b, count: 7, columns: 3, filter: .ps5) }
        #expect(go(.game(0), .right) == .game(1))
        #expect(go(.game(2), .right) == .game(2))
        #expect(go(.game(3), .left) == .game(3))
        #expect(go(.game(1), .up) == .filter(.ps5))
        #expect(go(.game(4), .down) == .game(6))
        #expect(go(.game(6), .down) == .game(6))
        #expect(go(.filter(.ps5), .down) == .game(0))
        #expect(go(.search, .left) == .search)
        #expect(go(.search, .right) == .filter(.all))
        #expect(go(.filter(.ps4), .right) == .sort)
    }
}

@MainActor @Suite struct GameLibraryTests {
    private func library(_ folder: URL, _ read: @escaping () async throws -> PSNLibrary.Listing) -> GameLibrary {
        let library = GameLibrary(folder: folder)
        library.token = { "t" }
        library.read = { _ in try await read() }
        library.log = { _ in }
        return library
    }

    @Test func keepsTheListAndTheFavorites() async throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var reads = 0, fail = false, purchases = true
        let lib = library(folder) {
            reads += 1
            if fail { throw PSNLibrary.Failure.http(503) }
            let played = game("P", "Played", minutes: 3, last: 100)
            return PSNLibrary.Listing(games: purchases ? [played, game("N", "Never", owned: true)] : [played], purchasedRead: purchases)
        }
        await lib.load()
        #expect(lib.games.map(\.titleID) == ["P", "N"] && lib.error == nil)
        await lib.load()
        #expect(reads == 1) // younger than 6 hours
        purchases = false
        await lib.load(force: true)
        #expect(reads == 2 && lib.games.map(\.titleID) == ["P", "N"]) // the purchases failed: they stay
        fail = true
        await lib.load(force: true)
        #expect(lib.games.count == 2 && lib.error == "A PSN não devolveu a lista de jogos (HTTP 503).")
        lib.toggleFavorite("p")
        #expect(lib.isFavorite("P_00"))

        let again = GameLibrary(folder: folder)
        #expect(again.games.map(\.titleID) == ["P", "N"] && again.isFavorite("P"))
        await again.load(force: true) // no login: nothing is erased
        again.token = { throw PSNAppLogin.Failure.noToken }
        again.log = { _ in }
        await again.load(force: true)
        #expect(again.games.count == 2 && again.error == nil)
        again.token = { throw URLError(.notConnectedToInternet) }
        await again.load(force: true)
        #expect(again.games.count == 2 && again.error?.hasPrefix("Sem conexão") == true)
    }

    @Test func anotherAccountStartsWithAnEmptyList() async throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = Gate<PSNLibrary.Listing>()
        var late = false
        let lib = library(folder) {
            if late { return try await gate.wait() }
            return PSNLibrary.Listing(games: [game("A", "Old account")])
        }
        await lib.load()
        lib.toggleFavorite("A")
        // The old account's list was still being read again when the account changed.
        late = true
        let reading = Task { await lib.load(force: true) }
        await gate.arrived()
        lib.forget()
        #expect(lib.games.isEmpty && !lib.loading && lib.isFavorite("A"))
        gate.answer(.success(PSNLibrary.Listing(games: [game("A", "Old account")])))
        await reading.value
        #expect(lib.games.isEmpty)
        #expect(GameLibrary(folder: folder).games.isEmpty) // nor on disk
    }

    @Test func neverReadsTwiceAtOnce() async throws {
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = Gate<PSNLibrary.Listing>()
        let lib = library(folder) { try await gate.wait() }
        let first = Task { await lib.load(force: true) }
        await gate.arrived()
        #expect(lib.loading)
        let second = Task { await lib.load(force: true) }
        for _ in 0..<20 { await Task.yield() }
        gate.answer(.success(PSNLibrary.Listing(games: [game("A", "A")])))
        await first.value
        await second.value
        #expect(gate.calls == 1 && !lib.loading && lib.games.count == 1)
    }
}

@MainActor @Suite struct PSNAppSessionTests {
    private final class Box {
        var saved: [PSNAppLogin.Tokens] = []
        var log: [String] = []
    }

    private func tokens(_ access: String, refresh: String = "r", valid: TimeInterval = 0) -> PSNAppLogin.Tokens {
        PSNAppLogin.Tokens(access: access, refresh: refresh, expires: Date().addingTimeInterval(valid))
    }

    private func session(_ box: Box, _ gate: Gate<PSNAppLogin.Tokens>) -> PSNAppSession {
        let stored = try? JSONEncoder().encode(tokens("old"))
        return PSNAppSession(load: { stored },
                             save: { box.saved.append(try! JSONDecoder().decode(PSNAppLogin.Tokens.self, from: $0)) },
                             forget: { box.saved = [] },
                             signIn: { [self] in tokens($0, valid: 3600) },
                             renew: { _ in try await gate.wait() },
                             log: { box.log.append($0) })
    }

    @Test func oneRenewalForEveryone() async throws {
        let box = Box(), gate = Gate<PSNAppLogin.Tokens>()
        let s = session(box, gate)
        let a = Task { try await s.validToken() }, b = Task { try await s.validToken() }
        await gate.arrived()
        for _ in 0..<20 { await Task.yield() }
        gate.answer(.success(tokens("new", refresh: "", valid: 3600)))
        #expect(try await a.value == "new")
        #expect(try await b.value == "new")
        #expect(gate.calls == 1 && box.saved.count == 1)
        #expect(s.tokens?.refresh == "r") // no new refresh token: the old one stays
        #expect(try await s.validToken() == "new" && gate.calls == 1)
    }

    @Test func anotherLoginDiscardsTheOldRenewal() async throws {
        let box = Box(), gate = Gate<PSNAppLogin.Tokens>()
        let s = session(box, gate)
        let a = Task { try await s.validToken() }
        await gate.arrived()
        try await s.connect(npsso: "other")
        gate.answer(.success(tokens("stale", valid: 3600)))
        #expect(try await a.value == "other")
        #expect(s.tokens?.access == "other" && box.saved.map(\.access) == ["other"])
    }

    @Test func signingOutDiscardsTheRenewal() async throws {
        let box = Box(), gate = Gate<PSNAppLogin.Tokens>()
        let s = session(box, gate)
        let a = Task { try await s.validToken() }
        await gate.arrived()
        s.disconnect()
        gate.answer(.failure(PSNAppLogin.Failure.refused(status: 400, code: "invalid_grant")))
        await #expect(throws: PSNAppLogin.Failure.self) { try await a.value }
        #expect(s.tokens == nil && !s.expired && box.saved.isEmpty)
    }

    @Test func invalidGrantExpiresTheLogin() async throws {
        let box = Box(), gate = Gate<PSNAppLogin.Tokens>()
        let s = session(box, gate)
        // No network and a server error say nothing about the login.
        for error in [URLError(.notConnectedToInternet) as Error, PSNAppLogin.Failure.refused(status: 503, code: "")] {
            let a = Task { try await s.validToken() }
            await gate.arrived()
            gate.answer(.failure(error))
            _ = await a.result
            #expect(!s.expired && s.isConnected)
        }
        let a = Task { try await s.validToken() }
        await gate.arrived()
        gate.answer(.failure(PSNAppLogin.Failure.refused(status: 400, code: "invalid_grant")))
        _ = await a.result
        #expect(s.expired && !s.isConnected && s.tokens != nil)
        #expect(box.log.last == "PSN: o acesso não foi renovado (HTTP 400, invalid_grant)")
        await #expect(throws: PSNAppLogin.Failure.self) { try await s.validToken() }
        #expect(gate.calls == 3)
        try await s.connect(npsso: "again")
        #expect(!s.expired && s.isConnected)
        s.disconnect()
        #expect(!s.expired && !s.isConnected)
    }
}
