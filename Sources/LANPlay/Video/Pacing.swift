import CoreVideo
import Foundation
import QuartzCore

/// How decoded frames are timed onto the screen.
enum FramePacing: String, Codable, CaseIterable, Identifiable {
    /// Each frame goes to the screen the moment it is decoded: least latency, but frames that
    /// arrive bunched up by the network are shown bunched up too.
    case immediate
    /// Frames wait in a one-frame buffer and are shown on an even beat locked to the display
    /// refresh: smoother motion for up to one extra frame of latency (~16 ms at 60 fps).
    case smooth

    var id: String { rawValue }
    var label: String {
        switch self {
        case .immediate: "Imediato: menor latência"
        case .smooth: "Suave: movimento mais regular"
        }
    }
}

struct PacingStats: Equatable {
    /// Share of frame-to-frame intervals more than 30% away from the stream's frame time.
    /// Metal outputs measure when frames actually reached the screen; the system output
    /// can only measure when they were handed to it.
    var irregularPct: Double = 0
    /// Frames whose picture changed (decoded-pixel check), when the output can tell.
    var changedFrames: Int?
    /// Frames waiting for the next beat (smooth mode only).
    var buffered: Int = 0
    var mode = "—"
    /// Arrival → screen on this device (Metal outputs only).
    var latency: LocalLatency?
    /// Frames decoded but not drawn because the screen was behind (immediate mode).
    var skipped = 0
}

/// Measures how even the gaps between shown frames are. Thread-safe.
final class PacingTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var last: CFTimeInterval = 0
    private var intervals = 0
    private var irregular = 0
    private let expected: CFTimeInterval

    init(fps: Int) { expected = 1 / Double(max(fps, 1)) }

    func frameShown(at time: CFTimeInterval = CACurrentMediaTime()) {
        lock.lock(); defer { lock.unlock() }
        defer { last = time }
        guard last > 0 else { return }
        let gap = time - last
        guard gap < 0.5 else { return } // a stall, not jitter
        intervals += 1
        if abs(gap - expected) > expected * 0.3 { irregular += 1 }
    }

    func take() -> Double {
        lock.lock(); defer { lock.unlock() }
        let pct = intervals > 0 ? Double(irregular) / Double(intervals) * 100 : 0
        intervals = 0
        irregular = 0
        return pct
    }
}

/// How long frames take on this device: from arriving off the network (assembled by libchiaki)
/// to being on screen (the display's own presentation time), and how much of that is decoding.
struct LocalLatency: Equatable {
    var avgMs: Double
    var p95Ms: Double
    var decodeMs: Double
}

/// Collects per-frame latencies between two `take()` calls. Thread-safe.
final class LatencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var shown: [Double] = []
    private var decode: [Double] = []

    /// `arrived` and `presented` are host times (CACurrentMediaTime's clock).
    func frameShown(arrived: CFTimeInterval, presented: CFTimeInterval) {
        let ms = (presented - arrived) * 1000
        guard ms > 0, ms < 1000 else { return } // clock mix-up or a stall: not a latency
        lock.lock(); shown.append(ms); lock.unlock()
    }

    func frameDecoded(ms: Double) {
        lock.lock(); decode.append(ms); lock.unlock()
    }

    func take() -> LocalLatency? {
        lock.lock(); defer { shown = []; decode = []; lock.unlock() }
        return Self.summarize(shown: shown, decode: decode)
    }

    static func summarize(shown: [Double], decode: [Double]) -> LocalLatency? {
        guard !shown.isEmpty else { return nil }
        let sorted = shown.sorted()
        let p95 = sorted[min(sorted.count - 1, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)]
        return LocalLatency(avgMs: shown.reduce(0, +) / Double(shown.count), p95Ms: p95,
                            decodeMs: decode.isEmpty ? 0 : decode.reduce(0, +) / Double(decode.count))
    }
}

/// The arrival time travels with each decoded frame as a pixel-buffer attachment, so a frame
/// shown later (held for interpolation, queued for the display link) is measured from its own arrival.
enum FrameClock {
    private static let key = "LANPlayArrival" as CFString

    static func stamp(_ buffer: CVPixelBuffer, arrived: CFTimeInterval) {
        CVBufferSetAttachment(buffer, key, NSNumber(value: arrived), .shouldNotPropagate)
    }

    static func arrival(of buffer: CVPixelBuffer) -> CFTimeInterval? {
        (CVBufferCopyAttachment(buffer, key, nil) as? NSNumber)?.doubleValue
    }
}
