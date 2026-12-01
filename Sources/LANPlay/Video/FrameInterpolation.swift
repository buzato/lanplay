import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import VideoToolbox

/// Smooths games that run below the stream's rate (a 30 fps game streamed at 60 fps).
///
/// The PS5 repeats each image of a 30 fps game twice. This keeps every frame back for one stream
/// frame (about 16.7 ms), and when a new image arrives after a repeat it shows, in the repeat's
/// place, an image halfway between the two:
///
///     arrives: A  A' B  B' C        A' and B' are repeats
///     shown:   –  A  AB B  BC       AB is made from A and B
///
/// While on it handles every repeat, frequent or not: a game that hovers between 45 and 60 fps
/// repeats a frame now and then, and each one left alone shows as a hitch. A game at a true
/// 60 fps has no repeats, so it only gets the one-frame delay. Repeats are told apart by the
/// decoded pixels (`PixelChangeDetector`), not by the console's say-so.
final class FrameInterpolation: @unchecked Sendable {
    enum State: Equatable {
        case running
        case unavailable(String)
    }

    /// Off: frames pass straight through. On: repeats become middle images. Compare: like on,
    /// and the plain (repeated) frame of each beat is handed back too, for a split screen.
    enum Mode: CaseIterable { case off, on, compare }

    /// One beat's result: the frame to show, and in compare mode the same beat without interpolation.
    struct Output {
        var show: CVPixelBuffer?
        var plain: CVPixelBuffer?
    }

    /// Makes the image halfway from the first buffer to the second, or nil when it cannot.
    typealias Engine = (CVPixelBuffer, CVPixelBuffer) -> CVPixelBuffer?

    private let engine: Engine
    private var held: (frame: CVPixelBuffer, isRepeat: Bool)?
    private var lastImage: CVPixelBuffer?
    private var failures = 0
    private var recentMs: [Double] = []
    /// Slower than this on average and the middle images arrive late: off for the session.
    /// A middle image is needed once per game frame (33 ms at 30 fps), and frames are shown on
    /// the display's beat from a small queue, so it has more than one stream frame of room.
    let budgetMs: Double

    private let lock = NSLock()
    private var _state = State.running
    private var _mode = Mode.on
    private var made = 0
    private var totalMs = 0.0

    init(budgetMs: Double = 26, engine: @escaping Engine) {
        self.budgetMs = budgetMs
        self.engine = engine
    }

    var state: State { lock.lock(); defer { lock.unlock() }; return _state }

    /// Can change at any time (from the main thread); takes effect on the next frame.
    var mode: Mode {
        get { lock.lock(); defer { lock.unlock() }; return _mode }
        set { lock.lock(); _mode = newValue; lock.unlock() }
    }

    /// For the diagnostics panel: what it is doing, and how long each interpolated image takes.
    func takeStatus() -> String {
        lock.lock(); defer { lock.unlock() }
        let avg = made > 0 ? totalMs / Double(made) : 0
        let perSecond = made
        made = 0
        totalMs = 0
        if case .unavailable(let why) = _state { return why }
        if _mode == .off { return "desligada (PS + R1 liga)" }
        let prefix = _mode == .compare ? "comparando" : "ligada"
        return perSecond > 0 ? String(format: "\(prefix) · %d/s · %.1f ms", perSecond, avg)
                             : "\(prefix) · jogo sem repetições"
    }

    private func set(_ s: State) {
        lock.lock(); _state = s; lock.unlock()
    }

    /// Takes one decoded stream frame and returns the frame to show in its place
    /// (show nil: keep the previous image on screen for this beat).
    func next(_ frame: CVPixelBuffer, isNewImage: Bool) -> Output {
        if case .unavailable = state { return Output(show: frame) }
        guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else {
            // The system interpolator takes 8-bit SDR only; HDR streams are 10-bit.
            passThrough(frame, isNewImage: isNewImage)
            set(.unavailable("indisponível com HDR: desligue o HDR"))
            return Output(show: frame)
        }

        let mode = self.mode
        guard mode != .off else {
            passThrough(frame, isNewImage: isNewImage)
            return Output(show: frame, plain: mode == .compare ? frame : nil)
        }

        let out: CVPixelBuffer?
        let plain = held?.frame
        if isNewImage {
            if let held, held.isRepeat, let previous = lastImage {
                out = timedInterpolation(from: previous, to: frame) ?? held.frame
            } else {
                out = held?.frame
            }
            lastImage = frame
        } else {
            out = held?.frame
        }
        held = (frame, !isNewImage)
        return Output(show: out, plain: mode == .compare ? plain : nil)
    }

    /// Back to showing frames as they come (the held one is skipped: one image shown twice).
    private func passThrough(_ frame: CVPixelBuffer, isNewImage: Bool) {
        held = nil
        if isNewImage { lastImage = frame }
    }

    private func timedInterpolation(from a: CVPixelBuffer, to b: CVPixelBuffer) -> CVPixelBuffer? {
        let start = CACurrentMediaTime()
        guard let out = engine(a, b) else {
            failures += 1
            if failures >= 10 { set(.unavailable("falhou; desligada nesta sessão")) }
            return nil
        }
        failures = 0
        let ms = (CACurrentMediaTime() - start) * 1000
        lock.lock(); made += 1; totalMs += ms; lock.unlock()
        // The first calls warm the interpolator up; judge the speed on the next 30.
        recentMs.append(ms)
        if recentMs.count > 35 { recentMs.removeFirst() }
        if recentMs.count == 35 {
            let avg = recentMs.dropFirst(5).reduce(0, +) / 30
            if avg > budgetMs {
                set(.unavailable(String(format: "lenta demais aqui (%.0f ms por imagem); desligada", avg)))
            }
        }
        return out
    }
}

#if !targetEnvironment(simulator) // not in the iOS / tvOS simulators
/// The interpolator built into macOS 26 (VideoToolbox, low-latency frame interpolation).
@available(macOS 26.0, iOS 26.0, tvOS 26.0, *)
final class SystemFrameInterpolator: @unchecked Sendable {
    private let processor = VTFrameProcessor()
    private var size: (width: Int, height: Int)?
    private var pool: CVPixelBufferPool?
    private var sourcePool: CVPixelBufferPool?
    private var transfer: VTPixelTransferSession?
    /// The decoder pads 1080 to 1088 rows; the interpolator wants exact sizes, so frames are
    /// copied (on the GPU) first. Each frame is used twice, as source then as previous.
    private var converted: (original: CVPixelBuffer, copy: CVPixelBuffer)?
    private var tick: Int64 = 0
    /// Why the last call returned nil (for the session log).
    private(set) var lastError: String?

    static var isSupported: Bool { VTLowLatencyFrameInterpolationConfiguration.isSupported }

    deinit {
        if size != nil { processor.endSession() }
        if let transfer { VTPixelTransferSessionInvalidate(transfer) }
    }

    /// The image halfway from `a` to `b`. Waits for the GPU (a few ms at 1080p).
    func midpoint(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> CVPixelBuffer? {
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b)
        guard CVPixelBufferGetWidth(a) == w, CVPixelBufferGetHeight(a) == h else { lastError = "tamanhos diferentes"; return nil }
        guard prepare(width: w, height: h), let pool else { return nil }
        guard let a = conform(a), let b = conform(b) else { lastError = "cópia do quadro falhou"; return nil }
        var dst: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &dst) == kCVReturnSuccess, let dst else {
            lastError = "sem buffer de saída"
            return nil
        }

        // Timestamps only need to be in order: previous, middle, source.
        tick += 2
        let t = { (v: Int64) in CMTime(value: v, timescale: 120) }
        guard let prev = VTFrameProcessorFrame(buffer: a, presentationTimeStamp: t(tick - 2)),
              let src = VTFrameProcessorFrame(buffer: b, presentationTimeStamp: t(tick)),
              let mid = VTFrameProcessorFrame(buffer: dst, presentationTimeStamp: t(tick - 1)),
              let params = VTLowLatencyFrameInterpolationParameters(
                sourceFrame: src, previousFrame: prev, interpolationPhase: [0.5], destinationFrames: [mid])
        else { lastError = "parâmetros recusados"; return nil }

        let done = DispatchSemaphore(value: 0)
        var failure: Error?
        processor.process(parameters: params) { _, error in
            failure = error
            done.signal()
        }
        // A frame later than this is no longer worth showing.
        guard done.wait(timeout: .now() + .milliseconds(30)) == .success else { lastError = "passou de 30 ms"; return nil }
        if let failure { lastError = String(describing: failure); return nil }
        CVBufferPropagateAttachments(b, dst) // colour matrix and transfer function for the renderer
        return dst
    }

    /// The frame as the interpolator wants it: no padding rows, from its own pool.
    private func conform(_ frame: CVPixelBuffer) -> CVPixelBuffer? {
        var l = 0, r = 0, t = 0, b = 0
        CVPixelBufferGetExtendedPixels(frame, &l, &r, &t, &b)
        if l == 0, r == 0, t == 0, b == 0 { return frame }
        if let converted, converted.original === frame { return converted.copy }
        guard let sourcePool, let transfer else { return nil }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, sourcePool, &out) == kCVReturnSuccess, let out,
              VTPixelTransferSessionTransferImage(transfer, from: frame, to: out) == noErr else { return nil }
        CVBufferPropagateAttachments(frame, out)
        converted = (frame, out)
        return out
    }

    private func prepare(width: Int, height: Int) -> Bool {
        if let size, size == (width, height) { return pool != nil }
        if size != nil { processor.endSession() }
        size = (width, height)
        pool = nil
        guard let config = VTLowLatencyFrameInterpolationConfiguration(
            frameWidth: width, frameHeight: height, numberOfInterpolatedFrames: 1) else {
            lastError = "configuração recusada para \(width)×\(height)"
            return false
        }
        do { try processor.startSession(configuration: config) } catch {
            lastError = "sessão: \(error)"
            return false
        }
        func makePool(_ base: [String: Any]) -> CVPixelBufferPool? {
            var attrs = base
            attrs[kCVPixelBufferMetalCompatibilityKey as String] = true
            var p: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &p)
            return p
        }
        pool = makePool(config.destinationPixelBufferAttributes)
        sourcePool = makePool(config.sourcePixelBufferAttributes)
        converted = nil
        if transfer == nil {
            var t: VTPixelTransferSession?
            VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &t)
            transfer = t
        }
        return pool != nil && sourcePool != nil && transfer != nil
    }
}
#endif
