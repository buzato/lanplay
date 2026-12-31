import AppKit
import SwiftUI
import Testing
@testable import LANPlay

/// The page under the tab bar, over the dimmed cover, as the shell will draw it.
@MainActor private func framed<V: View>(_ nav: HomeNav, _ page: V) -> some View {
    let art = Shots.cover("PPSA01547") ?? Shots.cover("PPSA01325")
    return ZStack(alignment: .top) {
        LookBackdrop(art: art, strength: 0.25)
        VStack(spacing: 0) { Color.clear.frame(height: 76); page }
    }
    .foregroundStyle(.white)
    .environment(\.look, art.map(LookPalette.from) ?? .own)
    .environmentObject(nav)
}

@MainActor @Suite struct SettingsShots {
    private func store() -> Store {
        let store = Store(inMemory: true)
        store.settings.interpolation = true
        store.settings.clipBuffer = true
        return store
    }

    private func columns(_ category: SettingsCategory, _ groups: [SettingGroup], pad: SettingsPad? = nil) -> some View {
        VStack(spacing: 0) {
            SettingsColumns(categories: SettingsCategory.allCases, category: category, groups: groups, pad: pad) { _ in }
                .padding(.horizontal, 42).padding(.top, 8)
            PadHints(hints: [("✕", "Mudar"), ("← →", "Ajustar"), ("○", "Voltar"), ("L1 R1", "Trocar de aba")])
        }
    }

    /// The categories that only need the store, through the real page.
    @Test func streamCategories() async throws {
        guard Shots.folder != nil else { return }
        let sizes: [(CGFloat, CGFloat)] = [(1000, 720), (1280, 800), (1728, 1080)]
        for (i, category) in [SettingsCategory.picture, .sound, .controls, .screen, .panel, .clips].enumerated() {
            let nav = HomeNav()
            nav.settingsCategory = category.rawValue
            for (width, height) in category == .picture ? sizes : [sizes[i % 2]] {
                nav.settingsCategory = category.rawValue
                try await Shots.save("ajustes-\(category)-\(Int(width))", width: width, height: height,
                                     framed(nav, SettingsPage().environmentObject(store())))
            }
            #expect(nav.settingsCategory == nil)
        }
    }

    @Test func otherCategories() async throws {
        guard Shots.folder != nil else { return }
        let nav = HomeNav(); nav.usingPad = true
        try await Shots.save("ajustes-perfis", width: 1000, height: 720, framed(nav, columns(
            .profiles, SettingsPage.profileGroups(["Grand Theft Auto VI", "Astro Bot"], edit: { _ in }, delete: { _ in }),
            pad: SettingsPad(inOptions: true, row: "profile.Astro Bot", action: 1))))
        try await Shots.save("ajustes-perfis-vazio", width: 1000, height: 720, framed(nav, columns(
            .profiles, SettingsPage.profileGroups([], edit: { _ in }, delete: { _ in }), pad: SettingsPad())))
        try await Shots.save("ajustes-conta", width: 1000, height: 720, framed(nav, columns(
            .account, SettingsPage.accountGroups(.init(accounts: ["Eu", "Conta 2"], gameConnected: true, game: "Astro Bot",
                                                       accountID: "AAAAAAAAAAA="), npsso: .constant(""), actions: .init()))))
        try await Shots.save("ajustes-conta-fora", width: 1280, height: 800, framed(nav, columns(
            .account, SettingsPage.accountGroups(.init(error: "A PSN não aceitou o npsso."), npsso: .constant("abc"), actions: .init()))))
        try await Shots.save("ajustes-atalhos", width: 1000, height: 720, framed(nav, columns(
            .integrations, SettingsPage.integrationGroups(notify: .constant(true), discord: .constant(""), console: "PS5 da sala"))))
        try await Shots.save("ajustes-sobre", width: 1000, height: 720, framed(nav, columns(
            .about, SettingsPage.aboutGroups(version: "1.0 (build 1)", open: { _ in }))))
    }

    @Test func consoleSheet() async throws {
        guard Shots.folder != nil else { return }
        try await Shots.save("sheet-console", width: 820, height: 640, ConsoleSettingsSheet(
            title: "Configurações de PS5 da sala",
            subtitle: "Valem só para este console. As gerais continuam valendo para os outros.",
            initial: store().settings) { _ in })
    }

    @Test func loginSheets() async throws {
        guard Shots.folder != nil else { return }
        try await Shots.save("sheet-parear", width: 560, height: 620,
                             PairSheet { _ in }.environmentObject(Store(inMemory: true)))
        try await Shots.save("sheet-psn", width: 560, height: 480, PSNLoginSheet())
    }

    @Test func quickMenu() async throws {
        guard Shots.folder != nil else { return }
        let items = [
            QuickMenuItem(id: "a", icon: "film.stack", title: "Interpolação", value: "desligada") { false },
            QuickMenuItem(id: "b", icon: "arrow.up.left.and.arrow.down.right", title: "Ajuste da imagem", value: "inteira") { false },
            QuickMenuItem(id: "c", icon: "rectangle.split.1x2", title: "Sincronia vertical", value: "desligada (menor latência)") { false },
            QuickMenuItem(id: "d", icon: "wand.and.stars", title: "Nitidez", value: "desligada") { false },
            QuickMenuItem(id: "e", icon: "gamecontroller", title: "Salvar configurações para Grand Theft Auto VI") { true },
            QuickMenuItem(id: "f", icon: "rectangle.portrait.and.arrow.right", title: "Sair do jogo…") { false },
        ]
        try await Shots.save("menu-rapido", width: 1000, height: 720, ZStack {
            LinearGradient(colors: [.white, .yellow], startPoint: .top, endPoint: .bottom)
            Color.black.opacity(0.35)
            QuickMenuView(title: "Menu rápido", items: items, selection: 2) { _ in }
        })
    }
}

@MainActor @Suite struct SettingsRowTests {
    private final class Box { var settings = StreamSettings() }

    private func rows(_ box: Box, perConsole: Bool) -> [SettingRow] {
        let binding = Binding(get: { box.settings }, set: { box.settings = $0 })
        return SettingsForm.categories.flatMap {
            SettingsForm.groups($0, binding, perConsole: perConsole, screens: ["Tela"], editMapping: {}).flatMap(\.rows)
        }
    }

    private func values(_ settings: StreamSettings) -> [String: String] {
        Dictionary(uniqueKeysWithValues: Mirror(reflecting: settings).children.map { ($0.label!, "\($0.value)") })
    }

    private func name(_ row: SettingRow) -> String { String(row.id.prefix { $0 != "." }) }

    /// Nothing of StreamSettings may lose its row.
    @Test func everySettingHasARow() {
        let box = Box()
        box.settings.clipBuffer = true
        let all = Set(values(box.settings).keys)
        // Optionals that are nil still show up in the mirror.
        #expect(all.contains("playScreen") && all.contains("overlayFields"))
        #expect(Set(rows(box, perConsole: false).map(name)) == all)
        #expect(Set(rows(box, perConsole: true).map(name)) == all.subtracting(["overlayFields", "overlayAtBottom"]))
        #expect(Set(SettingsForm.categories.map(\.id)).isSubset(of: SettingsCategory.allCases.map(\.id)))
    }

    /// Each row changes the property it is named after, and only that one.
    @Test func rowsChangeTheirOwnSetting() {
        let base = Box()
        base.settings.clipBuffer = true
        for id in rows(base, perConsole: false).map(\.id) where id != "mapping" {
            let box = Box()
            box.settings.clipBuffer = true
            if id == "overlayFields.reset" { box.settings.overlayFields = [] }
            let before = values(box.settings)
            var pad = SettingsPad(inOptions: true, row: id)
            let all = rows(box, perConsole: false)
            guard let row = all.first(where: { $0.id == id }), !row.disabled else { continue }
            switch row.control {
            case .slider: _ = pad.press(.right, rows: all)
            default: _ = pad.press(.cross, rows: all)
            }
            let after = values(box.settings)
            #expect(before.keys.filter { before[$0] != after[$0] } == [name(row)], "\(id)")
        }
    }

    @Test func disablingRules() {
        let box = Box()
        box.settings.hevc = false
        box.settings.renderer = .system
        box.settings.lightMode = .off
        let off = Set(rows(box, perConsole: true).filter(\.disabled).map(\.id))
        #expect(off == ["hdr", "pacing", "interpolation", "sharpness", "hdrBrightness", "lightColor"])
        box.settings = StreamSettings()
        box.settings.fps = 30
        box.settings.hdr = false
        #expect(Set(rows(box, perConsole: true).filter(\.disabled).map(\.id)) == ["interpolation", "hdrBrightness", "sdrOnNonHDRScreens"])
        box.settings = StreamSettings()
        box.settings.interpolation = true
        #expect(rows(box, perConsole: true).first { $0.id == "interpolation" }?.warning != nil)
    }

    @Test func controllerMovesBetweenColumns() {
        let box = Box()
        var pad = SettingsPad()
        let list = { self.rows(box, perConsole: true) }
        #expect(pad.press(.down, rows: list()) == .category(1))
        #expect(pad.press(.circle, rows: list()) == .leave)
        #expect(pad.press(.cross, rows: list()) == .none)
        #expect(pad.inOptions && pad.row == "resolution")
        _ = pad.press(.left, rows: list())      // 1080p → 720p
        #expect(box.settings.resolution == .p720 && pad.inOptions)
        _ = pad.press(.down, rows: list())
        _ = pad.press(.down, rows: list())
        #expect(pad.row == "bitrateKbps")
        _ = pad.press(.right, rows: list())
        #expect(box.settings.bitrateKbps == 21_000)
        _ = pad.press(.down, rows: list())      // a switch: ← goes back to the categories
        _ = pad.press(.left, rows: list())
        #expect(!pad.inOptions && box.settings.hevc)
        _ = pad.press(.right, rows: list())
        _ = pad.press(.circle, rows: list())
        #expect(!pad.inOptions)
    }
}
