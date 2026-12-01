import AVFoundation
import AVKit
#if os(macOS)
import AppKit
#endif

/// The game in a small floating window above every app (macOS Picture in Picture).
///
/// macOS only does PiP from a system video layer, so while it is on, the compressed frames are
/// also handed to an AVSampleBufferDisplayLayer, which decodes them by itself. The main Metal
/// path keeps running underneath.
///
/// Opening it waits for the layer to show real video: the PiP window takes its size from the
/// video, and opening it on an empty layer gave AppKit a NaN frame, which crashes the app.
/// So `toggle()` asks the console for a keyframe, feeds the layer from that keyframe on, and
/// opens the window once a few frames are in and AVKit says PiP is possible.
///
/// macOS bug (FB22411168): the PiP window draws this kind of layer pixel for pixel instead of
/// scaling it, so it showed only the bottom-left corner of the picture. While PiP is open the
/// source layer is kept exactly the size of the PiP window, and an empty system view that AVKit
/// lays on top is hidden. Both rely on AppKit's private class names ("PIPPanel",
/// "AVPictureInPictureCALayerHostView"); a macOS update that renames them brings the crop back.
@MainActor
final class PictureInPicture: NSObject, AVPictureInPictureSampleBufferPlaybackDelegate, AVPictureInPictureControllerDelegate {
    /// Set on the layer while it is sized to the PiP window, so the app's own layout leaves it alone.
    static let panelSizedKey = "lanplayPanelSized"
    let layer = AVSampleBufferDisplayLayer()
    private var controller: AVPictureInPictureController?
    private let feed = PiPFeed()
    private var opening: Task<Void, Never>?
    /// Called with the new state when PiP opens or closes (also from the PiP window's own buttons).
    var onChange: ((Bool) -> Void)?
    /// Asks the console for a keyframe (the layer cannot start decoding mid-stream).
    var requestKeyframe: (() -> Void)?
    /// Something to tell the user (PiP did not open).
    var onNotice: ((String) -> Void)?

    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    override init() {
        super.init()
        layer.videoGravity = .resizeAspect
        layer.opacity = 0.01 // must stay in the window's layer tree; the Metal layer covers it
        feed.layer = layer
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let c = AVPictureInPictureController(contentSource: source)
        c.requiresLinearPlayback = true // live: no seeking
        c.delegate = self
        controller = c
        c.addObserver(self, forKeyPath: "isPictureInPictureActive", options: [.new], context: nil)
    }

    nonisolated override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                           change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        let active = change?[.newKey] as? Bool ?? false
        MainActor.assumeIsolated {
            if !active, opening == nil { feed.active = false } // closed from its own window
            onChange?(active)
        }
    }

    var isActive: Bool { controller?.isPictureInPictureActive ?? false }

    /// The video thread's tap: frames go to the PiP layer only while PiP is on (or opening).
    nonisolated var sampleTap: (CMSampleBuffer, Bool) -> Void { { [feed] sample, keyframe in feed.push(sample, keyframe: keyframe) } }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive || opening != nil {
            opening?.cancel()
            opening = nil
            controller.stopPictureInPicture()
            feed.active = false
            return
        }
        feed.active = true          // from the next keyframe on
        requestKeyframe?()
        opening = Task { [weak self] in
            // Up to 4 s for a keyframe and a few decoded frames.
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled else { return }
                if self.feed.framesSinceKeyframe >= 3, controller.isPictureInPicturePossible {
                    self.opening = nil
                    controller.startPictureInPicture()
                    return
                }
                if self.feed.framesSinceKeyframe == 0, self.feed.waitedTicks % 10 == 9 { self.requestKeyframe?() }
                self.feed.waitedTicks += 1
            }
            guard let self, !Task.isCancelled else { return }
            self.opening = nil
            self.feed.active = false
            self.onNotice?("O Picture in Picture não abriu: o vídeo não chegou à janela flutuante. Tente de novo.")
        }
    }

    // MARK: macOS PiP window sizing (see the note on the class)

    #if os(macOS)
    private weak var panelContent: NSView?

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        DispatchQueue.main.async { self.attachToPanel() }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        DispatchQueue.main.async { self.detachFromPanel() }
    }

    private func attachToPanel() {
        guard let content = NSApp.windows.first(where: { $0.className == "PIPPanel" })?.contentView else { return }
        panelContent = content
        content.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(fitToPanel),
                                               name: NSView.frameDidChangeNotification, object: content)
        fitToPanel()
    }

    @objc private func fitToPanel() {
        guard let content = panelContent else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.setValue(true, forKey: Self.panelSizedKey)
        layer.frame = CGRect(origin: .zero, size: content.bounds.size)
        CATransaction.commit()
        func hideOverlay(_ v: NSView) {
            if v.className == "AVPictureInPictureCALayerHostView" { v.isHidden = true }
            v.subviews.forEach(hideOverlay)
        }
        hideOverlay(content)
    }

    private func detachFromPanel() {
        if let content = panelContent {
            NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: content)
        }
        panelContent = nil
        layer.setValue(false, forKey: Self.panelSizedKey)
        (layer.superlayer?.delegate as? NSView)?.needsLayout = true // back to the app's 16:9 frame
    }
    #endif

    func stop() {
        #if os(macOS)
        detachFromPanel()
        #endif
        opening?.cancel()
        opening = nil
        controller?.stopPictureInPicture()
        controller?.removeObserver(self, forKeyPath: "isPictureInPictureActive")
        controller = nil
        feed.active = false
    }

    // MARK: Playback delegate (a live stream: always playing, no timeline)

    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {}
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { false }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval skipInterval: CMTime) async {}
}

/// Thread-safe hand-off from the video queue to the PiP layer: starts at a keyframe, since the
/// layer's own decoder cannot begin in the middle of the stream.
final class PiPFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var _active = false
    private var _started = false
    private var _frames = 0
    weak var layer: AVSampleBufferDisplayLayer?
    /// Used by the opener only (main thread).
    var waitedTicks = 0

    var active: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _active }
        set {
            lock.lock()
            _active = newValue
            _started = false
            _frames = 0
            lock.unlock()
            waitedTicks = 0
            layer?.sampleBufferRenderer.flush()
        }
    }

    /// Frames handed to the layer since the keyframe it started from (0: still waiting for one).
    var framesSinceKeyframe: Int { lock.lock(); defer { lock.unlock() }; return _frames }

    /// Whether a frame should reach the layer, updating the keyframe state. Separate from
    /// `push` so the tests can check it without a layer.
    func admit(keyframe: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard _active else { return false }
        if !_started {
            guard keyframe else { return false }
            _started = true
        }
        _frames += 1
        return true
    }

    func push(_ sample: CMSampleBuffer, keyframe: Bool) {
        guard admit(keyframe: keyframe), let renderer = layer?.sampleBufferRenderer else { return }
        if renderer.status == .failed { renderer.flush() }
        // No timebase: show each frame as soon as it is decoded.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        renderer.enqueue(sample)
    }
}
