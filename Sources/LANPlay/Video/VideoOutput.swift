import AVFoundation
import CoreMedia
import QuartzCore

/// Where decoded video goes. Called on the video queue, one compressed frame at a time.
protocol VideoOutput: AnyObject {
    var layer: CALayer { get }
    /// Shows the frame. Returns false when decoding broke and a keyframe is needed. `newest` is
    /// false when more frames are already waiting: the frame is then decoded (the next ones depend
    /// on it) but not drawn, so a hiccup on screen never turns into lasting latency.
    func display(_ sample: CMSampleBuffer, format: CMVideoFormatDescription, arrived: CFTimeInterval, newest: Bool) -> Bool
    /// Short description for the diagnostics panel.
    var pathDescription: String { get }
    /// How evenly frames reached the screen since the last call.
    func takePacing() -> PacingStats
    /// The last frame at stream resolution, and whether it is HDR (PQ). Nil when unavailable.
    func snapshot() -> (image: CGImage, hdr: Bool)?
    /// How the picture fills a window that is not 16:9. Can change during the session.
    var scaling: VideoScaling { get set }
    /// Frame interpolation status for the panel since the last call; nil when it is off.
    func takeInterpolationStatus() -> String?
    /// Off → on → compare (split screen) → off. Nil when interpolation cannot run here.
    func cycleInterpolation() -> FrameInterpolation.Mode?
    var interpolationMode: FrameInterpolation.Mode? { get }
    /// 0...1; Metal outputs only.
    var sharpness: Float { get set }
    /// HDR light multiplier; Metal outputs only.
    var hdrBrightness: Float { get set }
    /// Wait for the display's refresh before showing a frame (Metal on the Mac only). Off: each
    /// frame goes to the screen as soon as it is drawn, up to one refresh sooner, and may tear.
    var vsync: Bool { get set }
}

extension VideoOutput {
    func takeInterpolationStatus() -> String? { nil }
    func cycleInterpolation() -> FrameInterpolation.Mode? { nil }
    var interpolationMode: FrameInterpolation.Mode? { nil }
}

/// The stream is 16:9; a MacBook screen is 16:10 and an ultrawide is 21:9.
enum VideoScaling: String, Codable, CaseIterable, Identifiable {
    case fit, zoom, stretch
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fit: "Imagem inteira (faixas pretas)"
        case .zoom: "Preencher (corta as bordas)"
        case .stretch: "Esticar"
        }
    }
    var shortLabel: String {
        switch self {
        case .fit: "inteira"
        case .zoom: "preencher"
        case .stretch: "esticar"
        }
    }
    var next: VideoScaling { Self.allCases[(Self.allCases.firstIndex(of: self)! + 1) % Self.allCases.count] }
}

enum VideoRendererMode: String, Codable, CaseIterable, Identifiable {
    case superResolution, metal, system
    var id: String { rawValue }
    var label: String {
        switch self {
        case .superResolution: "Metal + Super Resolution (MetalFX)"
        case .metal: "Metal, sem upscaling"
        case .system: "Sistema (AVFoundation)"
        }
    }
}

/// The original path: AVSampleBufferDisplayLayer decodes and shows each frame on its own.
final class SystemVideoOutput: VideoOutput {
    private let displayLayer = AVSampleBufferDisplayLayer()
    private let tracker: PacingTracker
    var layer: CALayer { displayLayer }
    var pathDescription: String { "AVFoundation" }

    func takePacing() -> PacingStats {
        PacingStats(irregularPct: tracker.take(), buffered: 0, mode: "imediato")
    }

    /// AVSampleBufferDisplayLayer keeps the decoded frames to itself.
    func snapshot() -> (image: CGImage, hdr: Bool)? { nil }

    // The system layer draws by itself: no sharpening or HDR gain here.
    var sharpness: Float = 0
    var hdrBrightness: Float = 1
    var vsync = true // the system layer always syncs

    var scaling: VideoScaling = .fit {
        didSet {
            displayLayer.videoGravity = switch scaling {
            case .fit: .resizeAspect
            case .zoom: .resizeAspectFill
            case .stretch: .resize
            }
        }
    }

    init(hdr: Bool, fps: Int = 60) {
        tracker = PacingTracker(fps: fps)
        displayLayer.videoGravity = .resizeAspect
        displayLayer.preventsDisplaySleepDuringVideoPlayback = true
        displayLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
        // Let the layer go above SDR white on EDR displays (MacBook Pro XDR, Pro Display XDR).
        if #available(macOS 26.0, iOS 26.0, tvOS 26.0, *) {
            displayLayer.preferredDynamicRange = hdr ? .high : .standard
        } else {
            #if !os(tvOS) // Apple TV: HDR comes from switching the TV's mode, not from the layer
            displayLayer.wantsExtendedDynamicRangeContent = hdr
            #endif
        }
    }

    func display(_ sample: CMSampleBuffer, format: CMVideoFormatDescription, arrived: CFTimeInterval, newest: Bool) -> Bool {
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            return false
        }
        // No timebase: every frame is shown as soon as it is decoded.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        renderer.enqueue(sample)
        tracker.frameShown()
        return true
    }
}

/// Own decoding + Metal drawing, which makes MetalFX upscaling and frame pacing possible.
final class MetalVideoOutput: NSObject, VideoOutput, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    private let metalLayer = CAMetalLayer()
    private let renderer: MetalRenderer
    private let pacing: FramePacing
    private let fps: Int
    private let tracker: PacingTracker
    private let latency: LatencyTracker

    /// The layer is only reconfigured when the value really changes and no display link drives
    /// it: changing a layer that CAMetalDisplayLink is presenting from its own thread corrupted
    /// memory and crashed the app at random when a session started (next30).
    var vsync = true {
        didSet {
            guard vsync != oldValue, !queued else { return }
            #if os(macOS)
            metalLayer.displaySyncEnabled = vsync
            // Without sync a third drawable only adds a frame of queueing.
            metalLayer.maximumDrawableCount = vsync ? 3 : 2
            #endif
        }
    }
    /// Arrival time of the newest decoded frame (guarded by frameLock).
    private var latestArrival: CFTimeInterval = 0
    /// Frames decoded but not drawn because a newer one was waiting (guarded by frameLock).
    private var skipped = 0
    private var decoder: HardwareDecoder?
    private var hdrConfigured: Bool?
    private let changeDetector = PixelChangeDetector()
    private var changedFrames = 0
    private var lastFrame: CVPixelBuffer?
    private let interpolation: FrameInterpolation?
    private let interpolationNote: String?
    var layer: CALayer { metalLayer }
    var pathDescription: String { renderer.lastPath }
    /// Read on the video and display-link threads; a torn read only misplaces one frame.
    var scaling: VideoScaling {
        get { renderer.scaling }
        set { renderer.scaling = newValue }
    }
    var sharpness: Float {
        get { renderer.sharpness }
        set { renderer.sharpness = newValue }
    }
    var hdrBrightness: Float {
        get { renderer.hdrBrightness }
        set { renderer.hdrBrightness = newValue }
    }

    // Smooth mode: decoded frames wait here for the display link's next beat.
    private let frameLock = NSLock()
    private var waiting: [(show: CVPixelBuffer, plain: CVPixelBuffer?)] = []
    private var displayLink: CAMetalDisplayLink?
    private var linkThread: Thread?
    private var linkRunLoop: CFRunLoop?

    init(upscaling: Bool, pacing: FramePacing, fps: Int, interpolate: Bool = false) throws {
        let renderer = try MetalRenderer()
        self.renderer = renderer
        self.pacing = pacing
        self.fps = fps
        tracker = PacingTracker(fps: fps)
        latency = LatencyTracker()
        // Built whenever it can run, so it can be switched on during the session to compare.
        (interpolation, interpolationNote) = Self.makeInterpolation(possible: fps == 60, wanted: interpolate)
        super.init()
        renderer.upscaling = upscaling
        metalLayer.device = renderer.device
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
        metalLayer.maximumDrawableCount = 3
        configure(hdr: false)
        if pacing == .smooth || interpolation?.mode == .on { startDisplayLink(fps: fps) }
    }

    deinit {
        displayLink?.invalidate()
        if let linkRunLoop { CFRunLoopStop(linkRunLoop) }
    }

    private static func makeInterpolation(possible: Bool, wanted: Bool) -> (FrameInterpolation?, String?) {
        guard possible else { return (nil, wanted ? "só com 60 fps" : nil) }
        #if targetEnvironment(simulator)
        return (nil, wanted ? "indisponível no simulador" : nil)
        #else
        guard #available(macOS 26.0, iOS 26.0, tvOS 26.0, *) else { return (nil, wanted ? "requer o sistema 26" : nil) }
        guard SystemFrameInterpolator.isSupported else { return (nil, wanted ? "sem suporte neste Mac" : nil) }
        let engine = SystemFrameInterpolator()
        let interp = FrameInterpolation { engine.midpoint($0, $1) }
        interp.mode = wanted ? .on : .off
        return (interp, nil)
        #endif
    }

    func takeInterpolationStatus() -> String? {
        guard let interpolation else { return interpolationNote }
        let status = interpolation.takeStatus()
        return interpolation.mode == .off && !hasShownInterpolation ? nil : status
    }
    /// The panel only mentions interpolation once it has been switched on in this session.
    private var hasShownInterpolation = false

    var interpolationMode: FrameInterpolation.Mode? { interpolation?.mode }

    func cycleInterpolation() -> FrameInterpolation.Mode? {
        guard let interpolation else { return nil }
        let all = FrameInterpolation.Mode.allCases
        interpolation.mode = all[(all.firstIndex(of: interpolation.mode)! + 1) % all.count]
        hasShownInterpolation = true
        if interpolation.mode != .off, !queued { startDisplayLink(fps: fps) }
        return interpolation.mode
    }

    /// Once a display link drives the layer, every frame must go through it: asking the layer
    /// for a drawable directly then throws (and crashed the app when interpolation was switched
    /// off). So the queue stays in use for the rest of the session once the link has started.
    private var linkStarted = false
    private var queued: Bool {
        frameLock.lock(); defer { frameLock.unlock() }
        return linkStarted
    }

    func takePacing() -> PacingStats {
        frameLock.lock()
        let buffered = waiting.count, changed = changedFrames, skippedNow = skipped
        changedFrames = 0
        skipped = 0
        frameLock.unlock()
        return PacingStats(irregularPct: tracker.take(), changedFrames: changed, buffered: buffered,
                           mode: !queued ? "imediato"
                               : pacing == .smooth || interpolation?.mode == .off ? "suave" : "suave (interpolação)",
                           latency: latency.take(), skipped: skippedNow)
    }

    func display(_ sample: CMSampleBuffer, format: CMVideoFormatDescription, arrived: CFTimeInterval, newest: Bool) -> Bool {
        if decoder == nil || !CMFormatDescriptionEqual(decoder!.format, otherFormatDescription: format) {
            decoder = try? HardwareDecoder(format: format)
        }
        guard let decoder else { return false }
        let decodeStart = CACurrentMediaTime()
        guard let frame = decoder.decode(sample) else { return false }
        latency.frameDecoded(ms: (CACurrentMediaTime() - decodeStart) * 1000)
        FrameClock.stamp(frame, arrived: arrived)
        frameLock.lock(); latestArrival = arrived; frameLock.unlock()
        let changed = changeDetector.isChanged(frame)
        frameLock.lock()
        if changed { changedFrames += 1 }
        lastFrame = frame
        frameLock.unlock()

        configure(hdr: CVBufferCopyAttachment(frame, kCVImageBufferTransferFunctionKey, nil) as? String
                  == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)

        // With interpolation on, the frame shown now may be an earlier one or a made-up middle one.
        let result = interpolation?.next(frame, isNewImage: changed) ?? FrameInterpolation.Output(show: frame)
        guard let frame = result.show else { return true }
        let plain = result.plain

        if queued {
            frameLock.lock()
            waiting.append((frame, plain))
            // Keep at most two frames waiting so latency cannot pile up.
            if waiting.count > 2 { waiting.removeFirst(waiting.count - 2) }
            frameLock.unlock()
            return true
        }

        // Behind: skip drawing this one, the newer frame already waiting will be shown instead.
        guard newest else {
            frameLock.lock(); skipped += 1; frameLock.unlock()
            return true
        }
        guard metalLayer.drawableSize.width > 0,
              let drawable = metalLayer.nextDrawable() else { return true }
        draw(frame, plain: plain, into: drawable)
        return true
    }

    /// With `plain`, the left half shows `frame` and the right half shows `plain`.
    private func draw(_ frame: CVPixelBuffer, plain: CVPixelBuffer? = nil, into drawable: CAMetalDrawable) {
        guard let commands = renderer.makeCommandBuffer() else { return }
        if let plain {
            renderer.encode(frame, into: drawable.texture, commandBuffer: commands, columns: 0...0.5)
            renderer.encode(plain, into: drawable.texture, commandBuffer: commands, columns: 0.5...1)
        } else {
            renderer.encode(frame, into: drawable.texture, commandBuffer: commands)
        }
        // Measure when the frame really reached the screen (aligned to the display refresh),
        // not when it arrived from the network.
        let tracker = self.tracker, latency = self.latency
        // A made-up middle frame (interpolation) first shows the newest real frame's content.
        frameLock.lock(); let fallback = latestArrival; frameLock.unlock()
        let arrived = FrameClock.arrival(of: frame) ?? fallback
        #if targetEnvironment(simulator)
        tracker.frameShown(at: CACurrentMediaTime()) // the simulators do not report presentation
        if arrived > 0 { latency.frameShown(arrived: arrived, presented: CACurrentMediaTime()) }
        #else
        drawable.addPresentedHandler { shown in
            guard shown.presentedTime > 0 else { return }
            tracker.frameShown(at: shown.presentedTime)
            if arrived > 0 { latency.frameShown(arrived: arrived, presented: shown.presentedTime) }
        }
        #endif
        commands.present(drawable)
        commands.commit()
    }

    func snapshot() -> (image: CGImage, hdr: Bool)? {
        frameLock.lock(); let frame = lastFrame; frameLock.unlock()
        guard let frame, let renderer = try? MetalRenderer(device: self.renderer.device) else { return nil }
        let hdr = CVBufferCopyAttachment(frame, kCVImageBufferTransferFunctionKey, nil) as? String
            == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String
        renderer.upscaling = false
        return renderer.snapshot(frame, hdr: hdr).map { ($0, hdr) }
    }

    // MARK: - Smooth pacing

    private func startDisplayLink(fps: Int) {
        // Flip the switch before the link exists, so the video thread stops drawing directly first.
        frameLock.lock()
        let already = linkStarted
        linkStarted = true
        frameLock.unlock()
        guard !already else { return }
        #if os(macOS)
        // The link paces frames itself: back to the default layer setup before it takes over.
        metalLayer.displaySyncEnabled = true
        metalLayer.maximumDrawableCount = 3
        #endif
        let link = CAMetalDisplayLink(metalLayer: metalLayer)
        link.delegate = self
        // Tick at the stream's rate, locked to the display's vsync (every 2nd refresh at 120 Hz).
        let rate = Float(fps)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        link.preferredFrameLatency = 1
        displayLink = link
        let thread = Thread { [weak self] in
            self?.linkRunLoop = CFRunLoopGetCurrent()
            link.add(to: .current, forMode: .default)
            RunLoop.current.run()
        }
        thread.name = "lanplay.display-link"
        thread.qualityOfService = .userInteractive
        linkThread = thread
        thread.start()
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        frameLock.lock()
        let next = waiting.isEmpty ? nil : waiting.removeFirst()
        frameLock.unlock()
        // No new frame for this beat: leave the previous image on screen.
        guard let next, metalLayer.drawableSize.width > 0 else { return }
        draw(next.show, plain: next.plain, into: update.drawable)
    }

    /// HDR: half-float pixels tagged as BT.2100 PQ, so macOS maps them onto the EDR range.
    private func configure(hdr: Bool) {
        guard hdrConfigured != hdr else { return }
        hdrConfigured = hdr
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if hdr {
            metalLayer.pixelFormat = .rgba16Float
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.itur_2100_PQ)
            #if !os(tvOS)
            metalLayer.wantsExtendedDynamicRangeContent = true
            metalLayer.edrMetadata = CAEDRMetadata.hdr10(minLuminance: 0.005, maxLuminance: 1000, opticalOutputScale: 100)
            #endif
        } else {
            metalLayer.pixelFormat = .bgra8Unorm
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.itur_709)
            #if !os(tvOS)
            metalLayer.wantsExtendedDynamicRangeContent = false
            metalLayer.edrMetadata = nil
            #endif
        }
        CATransaction.commit()
    }
}
