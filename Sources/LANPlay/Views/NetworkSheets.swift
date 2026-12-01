import CChiaki
import SwiftUI

/// "Testar a rede…": pings the console, reads the Wi-Fi link and suggests settings.
struct NetworkTestSheet: View {
    let console: Console
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var result: NetworkTest.Result?
    @State private var running = true
    @State private var applied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Teste de rede até \(console.nickname)").font(.title2.bold())
            if running {
                HStack { ProgressView().controlSize(.small); Text("Medindo por uns 5 segundos…") }
            } else if let r = result {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow { Text("Latência").foregroundStyle(.secondary); Text(String(format: "%.1f ms", r.rttMs)) }
                    GridRow { Text("Variação").foregroundStyle(.secondary); Text(String(format: "%.1f ms", r.jitterMs)) }
                    GridRow { Text("Perda").foregroundStyle(.secondary); Text(String(format: "%.1f %%", r.lossPct)) }
                    GridRow {
                        Text("Conexão do Mac").foregroundStyle(.secondary)
                        Text(r.linkMbps.map { "Wi-Fi \(r.band ?? "") a \(Int($0)) Mbps" } ?? "cabo")
                    }
                }
                Divider()
                Text("Recomendado").font(.headline)
                let rec = r.recommendation
                Text("Bitrate \(rec.bitrateKbps / 1000) Mbps · ritmo \(rec.pacing == .smooth ? "suave" : "imediato") · buffer de áudio \(rec.audioBufferMs) ms")
                ForEach(rec.notes, id: \.self) { Text("• \($0)").font(.callout) }
                if let applied { Text(applied).font(.callout).foregroundStyle(.green) }
            } else {
                Text("O console não respondeu. Ele está ligado e nesta rede?").foregroundStyle(.orange)
            }
            HStack {
                Button("Testar de novo") { run() }.disabled(running)
                Spacer()
                if let rec = result?.recommendation {
                    Button("Aplicar às gerais") { apply(rec, toConsole: false) }
                    Button("Aplicar a este console") { apply(rec, toConsole: true) }.buttonStyle(.borderedProminent)
                }
                Button("Fechar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear(perform: run)
    }

    private func run() {
        running = true
        applied = nil
        let host = console.host, ps5 = console.ps5
        Task.detached {
            let r = NetworkTest.run(host: host, ps5: ps5)
            await MainActor.run { result = r; running = false }
        }
    }

    private func apply(_ rec: NetworkTest.Recommendation, toConsole: Bool) {
        func patch(_ s: inout StreamSettings) {
            s.bitrateKbps = rec.bitrateKbps
            s.pacing = rec.pacing
            s.audioBufferMs = rec.audioBufferMs
        }
        if toConsole, let i = store.consoles.firstIndex(where: { $0.id == console.id }) {
            var s = store.consoles[i].settings ?? store.settings
            patch(&s)
            store.consoles[i].settings = s
            applied = "Aplicado às configurações de \(console.nickname)."
        } else {
            patch(&store.settings)
            applied = "Aplicado às configurações gerais."
        }
    }
}

/// "Acesso fora de casa…": the home's public address and the router's port forwarding,
/// for connecting without PSN (or when PSN cannot get through).
struct AwayAccessSheet: View {
    let console: Console
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var working = false
    @State private var upnpResult: String?

    private var ports: String {
        "TCP 9295 · UDP 9296 e 9297 · UDP \(console.ps5 ? "9302" : "987")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Acesso fora de casa").font(.title2.bold())
            Text("Fora desta rede, o LANPlay tenta primeiro este endereço e depois a PSN. Funciona quando a PSN não consegue atravessar o roteador (NAT tipo 3).")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("IP público ou nome DDNS (ex.: minhacasa.ddns.net)", text: $address)
                .textFieldStyle(.roundedBorder)
            GroupBox("Portas a redirecionar para \(console.host)") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(ports).font(.body.monospaced())
                    Text("Use um IP fixo para o console no roteador (reserva de DHCP), senão o redirecionamento se perde.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Abrir as portas pelo UPnP") { openPorts() }.disabled(working)
                        if working { ProgressView().controlSize(.small) }
                    }
                    if let upnpResult { Text(upnpResult).font(.callout).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Salvar") { save(); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear { address = console.externalHost ?? "" }
    }

    private func save() {
        guard let i = store.consoles.firstIndex(where: { $0.id == console.id }) else { return }
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        store.consoles[i].externalHost = trimmed.isEmpty ? nil : trimmed
    }

    private func openPorts() {
        working = true
        upnpResult = nil
        let ip = console.host, ps5 = console.ps5
        Task.detached {
            var external = [CChar](repeating: 0, count: 64), err = [CChar](repeating: 0, count: 256)
            let opened = lp_upnp_forward(ip, ps5, &external, external.count, &err, err.count)
            let ext = String(cString: external), why = String(cString: err)
            await MainActor.run {
                working = false
                if !ext.isEmpty, address.isEmpty { address = ext }
                upnpResult = opened == 4
                    ? "Portas abertas. Endereço público: \(ext.isEmpty ? "?" : ext)."
                    : "Não deu certo: \(why)\(ext.isEmpty ? "" : " Endereço público: \(ext).")"
            }
        }
    }
}
