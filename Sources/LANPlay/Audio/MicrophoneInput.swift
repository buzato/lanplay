import AVFoundation

/// Captures the Mac's microphone (or any input device, AirPods included) and hands out
/// interleaved stereo S16 at 48 kHz, the format the console's voice chat takes.
final class MicrophoneInput {
    enum Failure: LocalizedError {
        case denied, noInput, converter
        var errorDescription: String? {
            switch self {
            case .denied: "O LANPlay não tem permissão para o microfone (Ajustes do Sistema → Privacidade → Microfone)."
            case .noInput: "Nenhum microfone encontrado."
            case .converter: "Não foi possível converter o áudio do microfone."
            }
        }
    }

    /// Called on the audio thread with each converted block.
    var onPCM: ((UnsafePointer<Int16>, Int) -> Void)?
    private let engine = AVAudioEngine()
    private(set) var running = false

    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start() throws {
        guard !running else { return }
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.channelCount > 0, inFormat.sampleRate > 0 else { throw Failure.noInput }
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else { throw Failure.converter }
        if inFormat.channelCount == 1 { converter.channelMap = [0, 0] } // mono mic to both sides

        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(inFormat.sampleRate / 100), format: inFormat) { [weak self] buffer, _ in
            guard let self else { return }
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 48_000 / inFormat.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, out.frameLength > 0, let data = out.int16ChannelData?[0] else { return }
            self.onPCM?(data, Int(out.frameLength))
        }
        engine.prepare()
        try engine.start()
        running = true
    }

    func stop() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
    }
}
