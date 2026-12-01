import Foundation

/// Spots the moments worth a notification: a console that was in rest mode turned on, or a
/// console started a different game. The first look at a console after launch only sets the
/// baseline, so opening the app never announces what was already true.
///
/// PSN presence sometimes says "no game" for a moment while one is open (another device
/// streaming, the game in the background), so a missing game does not count as the game
/// closing: the same game is announced again only after the console has been in rest mode.
struct ConsoleWatch {
    enum Event: Equatable {
        case turnedOn(console: String)
        case startedGame(console: String, game: String, titleID: String)
    }

    struct Seen: Equatable { var on: Bool; var titleID: String? }
    private var seen: [UUID: Seen] = [:]

    /// `on` nil means the console was not found on the network this time (no change recorded).
    mutating func update(id: UUID, name: String, on: Bool?, game: (titleID: String, name: String)?) -> [Event] {
        guard let on else { return [] }
        // On with no game reported: keep what was open (see the note above).
        let now = Seen(on: on, titleID: on ? (game?.titleID ?? seen[id]?.titleID) : nil)
        defer { seen[id] = now }
        guard let before = seen[id] else { return [] }
        var events: [Event] = []
        if on, !before.on { events.append(.turnedOn(console: name)) }
        if let game, on, game.titleID != before.titleID {
            events.append(.startedGame(console: name, game: game.name, titleID: game.titleID))
        }
        return events
    }
}
