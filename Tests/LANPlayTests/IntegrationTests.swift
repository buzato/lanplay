import Foundation
import Testing
@testable import LANPlay

@Suite struct IntegrationTests {
    @Test func linksAreReadInPortugueseAndEnglish() {
        #expect(AppLink(URL(string: "lanplay://conectar")!) == .connect(nil))
        #expect(AppLink(URL(string: "lanplay://connect?console=PS5-126")!) == .connect("PS5-126"))
        #expect(AppLink(URL(string: "lanplay://repouso?console=Sala")!) == .rest("Sala"))
        #expect(AppLink(URL(string: "LANPLAY://Acordar")!) == .wake(nil))
        #expect(AppLink(URL(string: "lanplay://clipe")!) == .clip)
        #expect(AppLink(URL(string: "lanplay://voz")!) == .voice(nil))
        #expect(AppLink(URL(string: "lanplay://fazer-cafe")!) == nil)
        #expect(AppLink(URL(string: "https://conectar")!) == nil)
    }

    @Test func linkPicksTheConsoleByNameThenFavouriteThenFirst() {
        func c(_ n: String) -> Console {
            Console(nickname: n, host: "1.1.1.1", ps5: true, registKey: Data(), rpKey: Data(), mac: Data(), accountID: Data())
        }
        let sala = c("PS5 da Sala"), quarto = c("Quarto")
        let all = [sala, quarto]
        #expect(AppLink.console(named: "ps5 da sala", in: all, favourite: nil)?.id == sala.id)
        #expect(AppLink.console(named: nil, in: all, favourite: quarto.id)?.id == quarto.id)
        #expect(AppLink.console(named: nil, in: all, favourite: nil)?.id == sala.id)
        #expect(AppLink.console(named: "Cozinha", in: all, favourite: nil) == nil)
    }

    @Test func discordFrameIsOpLengthJson() throws {
        let d = try #require(DiscordPresence.frame(op: 1, ["cmd": "SET_ACTIVITY"]))
        #expect(Array(d.prefix(4)) == [1, 0, 0, 0])
        let length = Int(d[4]) | Int(d[5]) << 8
        #expect(length == d.count - 8)
        let json = try JSONSerialization.jsonObject(with: d.dropFirst(8)) as? [String: String]
        #expect(json?["cmd"] == "SET_ACTIVITY")
    }
}
