#if os(macOS)
import Foundation
import Network

/// Listens for the iPhone companion during a Mac session (see CompanionPad). One phone at a
/// time; a phone must send this Mac's 4-digit code, which the Mac shows when a phone asks.
@MainActor
final class CompanionServer {
    var onState: ((CompanionPad.State?) -> Void)?
    var onNotice: ((String) -> Void)?
    let code = CompanionPad.storedCode()
    private var listener: NWListener?
    private var connection: NWConnection?
    /// Wrong codes this session; past 10 the Mac stops listening (no guessing the code).
    private var failures = 0
    private let queue = DispatchQueue(label: "lanplay.companion")

    func start() {
        guard listener == nil, failures <= 10 else { return }
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        guard let l = try? NWListener(using: params) else { return }
        l.service = NWListener.Service(name: Host.current().localizedName ?? "Mac", type: CompanionPad.service)
        l.newConnectionHandler = { [weak self] c in
            DispatchQueue.main.async { self?.accept(c) }
        }
        l.stateUpdateHandler = { state in
            if case .failed(let e) = state { SessionLog.shared.write("Controle no iPhone: escuta falhou (\(e))") }
        }
        l.start(queue: queue)
        listener = l
    }

    /// Ends listening; `reset` also forgets the wrong-code count (a new session).
    func stop(reset: Bool = false) {
        if reset { failures = 0 }
        listener?.cancel()
        listener = nil
        drop(notice: nil)
    }

    private func accept(_ c: NWConnection) {
        connection?.cancel() // the newest phone wins
        connection = c
        var trusted = false
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                DispatchQueue.main.async { if self?.connection === c { self?.drop(notice: trusted ? "iPhone desconectado." : nil) } }
            default: break
            }
        }
        c.start(queue: queue)
        func receive() {
            c.receive(minimumIncompleteLength: CompanionPad.frameSize, maximumLength: CompanionPad.frameSize) { [weak self] data, _, done, error in
                guard let data, let frame = CompanionPad.Frame(data), error == nil else {
                    if done || error != nil { c.cancel() } else { receive() }
                    return
                }
                DispatchQueue.main.async {
                    guard let self, self.connection === c else { return }
                    switch frame.kind {
                    case .hello:
                        if frame.word == self.code {
                            trusted = true
                            self.send(.init(kind: .ok), on: c)
                            self.onNotice?("iPhone conectado como touchpad e giroscópio.")
                        } else {
                            self.failures += 1
                            self.send(.init(kind: .needCode), on: c)
                            self.onNotice?("Um iPhone quer ser controle: digite o código \(self.code) nele.")
                            if self.failures > 10 {
                                SessionLog.shared.write("Controle no iPhone: código errado demais, escuta desligada nesta sessão")
                                self.stop()
                            }
                        }
                    case .state where trusted: self.onState?(frame.state)
                    case .bye: c.cancel()
                    default: break
                    }
                }
                if !done { receive() }
            }
        }
        receive()
    }

    private func send(_ frame: CompanionPad.Frame, on c: NWConnection) {
        c.send(content: frame.data, completion: .contentProcessed { _ in })
    }

    private func drop(notice: String?) {
        connection?.cancel()
        connection = nil
        onState?(nil)
        if let notice { onNotice?(notice) }
    }
}
#endif
