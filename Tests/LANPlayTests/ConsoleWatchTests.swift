import Foundation
import Testing
@testable import LANPlay

struct ConsoleWatchTests {
    let id = UUID()

    @Test func firstLookOnlySetsTheBaseline() {
        var w = ConsoleWatch()
        #expect(w.update(id: id, name: "PS5", on: true, game: ("PPSA01547_00", "GTA VI")).isEmpty)
    }

    @Test func turningOnAndOpeningAGame() {
        var w = ConsoleWatch()
        _ = w.update(id: id, name: "PS5", on: false, game: nil)
        #expect(w.update(id: id, name: "PS5", on: true, game: nil) == [.turnedOn(console: "PS5")])
        #expect(w.update(id: id, name: "PS5", on: true, game: ("PPSA01547_00", "GTA VI"))
                == [.startedGame(console: "PS5", game: "GTA VI", titleID: "PPSA01547_00")])
        #expect(w.update(id: id, name: "PS5", on: true, game: ("PPSA01547_00", "GTA VI")).isEmpty)
    }

    @Test func notFoundChangesNothing() {
        var w = ConsoleWatch()
        _ = w.update(id: id, name: "PS5", on: false, game: nil)
        #expect(w.update(id: id, name: "PS5", on: nil, game: nil).isEmpty)
        #expect(w.update(id: id, name: "PS5", on: true, game: nil) == [.turnedOn(console: "PS5")])
    }

    @Test func sameGameAfterRestIsAnnouncedAgain() {
        var w = ConsoleWatch()
        _ = w.update(id: id, name: "PS5", on: true, game: ("A", "Jogo"))
        _ = w.update(id: id, name: "PS5", on: false, game: nil)
        #expect(w.update(id: id, name: "PS5", on: true, game: ("A", "Jogo")).count == 2)
    }

    /// Presence dropping the game for a moment does not announce it again.
    @Test func presenceFlapIsNotANewGame() {
        var w = ConsoleWatch()
        _ = w.update(id: id, name: "PS5", on: true, game: ("A", "GTA VI"))
        #expect(w.update(id: id, name: "PS5", on: true, game: nil).isEmpty)
        #expect(w.update(id: id, name: "PS5", on: true, game: ("A", "GTA VI")).isEmpty)
        #expect(w.update(id: id, name: "PS5", on: true, game: ("B", "Astro Bot")).count == 1)
    }

    @Test func openLink() {
        #expect(AppLink(URL(string: "lanplay://abrir")!) == .open)
    }
}
