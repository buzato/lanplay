import Foundation
import CChiaki

private final class PairingSink: @unchecked Sendable {
    var onResult: ((Int32, LPRegisteredHost?) -> Void)?
    var onLog: ((String) -> Void)?
}

private let pairingResult: LPRegistCb = { ctx, result, host in
    let s = Unmanaged<PairingSink>.fromOpaque(ctx!).takeUnretainedValue()
    s.onResult?(result, host?.pointee)
}

private let pairingLog: LPLogCb = { ctx, _, msg in
    guard let msg else { return }
    Unmanaged<PairingSink>.fromOpaque(ctx!).takeUnretainedValue().onLog?(String(cString: msg))
}

/// Pairs ("registers") the Mac with the console using the 8-digit code shown on the PS5
/// under Settings → System → Remote Play → Link Device.
@MainActor
final class Pairing: ObservableObject {
    @Published private(set) var busy = false
    @Published var error: String?
    @Published private(set) var lastLog = ""

    private var handle: OpaquePointer?
    private var ctx: UnsafeMutableRawPointer?

    func start(host: String, ps5: Bool, accountID: Data, pin: UInt32, completion: @escaping (Console) -> Void) {
        guard !busy else { return }
        guard accountID.count == 8 else {
            error = "O ID da conta PSN precisa ter 8 bytes em base64."
            return
        }
        error = nil
        busy = true

        let sink = PairingSink()
        sink.onLog = { [weak self] msg in DispatchQueue.main.async { self?.lastLog = msg } }
        sink.onResult = { [weak self] result, host2 in
            DispatchQueue.main.async {
                guard let self else { return }
                self.finish()
                switch result {
                case 0:
                    guard var h = host2 else { return }
                    let nickname = withUnsafeBytes(of: &h.nickname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
                    let console = Console(
                        nickname: nickname.isEmpty ? "PS5" : nickname,
                        host: host,
                        ps5: ps5,
                        registKey: withUnsafeBytes(of: &h.regist_key) { Data($0) },
                        rpKey: withUnsafeBytes(of: &h.rp_key) { Data($0) },
                        mac: withUnsafeBytes(of: &h.mac) { Data($0) },
                        accountID: accountID)
                    completion(console)
                case 2:
                    self.error = "Pareamento cancelado."
                default:
                    self.error = "O console recusou o pareamento. Confira o código de 8 dígitos (ele muda a cada vez que a tela é aberta) e o ID da conta. Detalhe: \(self.lastLog)"
                }
            }
        }

        let ctx = Unmanaged.passRetained(sink).toOpaque()
        self.ctx = ctx
        var account = [UInt8](accountID)
        handle = host.withCString { lp_regist_start($0, ps5, &account, pin, pairingResult, pairingLog, ctx) }
        if handle == nil {
            finish()
            error = "Não foi possível iniciar o pareamento."
        }
    }

    private func finish() {
        busy = false
        let h = handle
        let c = ctx
        handle = nil
        ctx = nil
        DispatchQueue.global().async {
            if let h { lp_regist_free(h) }
            if let c { Unmanaged<PairingSink>.fromOpaque(c).release() }
        }
    }
}
