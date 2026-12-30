import AppKit
import AVFoundation
import ImageIO
import CoreImage

/// Published movies are replaced as a unit. Sequence backups are never used for normal playback.
enum ClipMedia {
    static func movieURL(id: String) -> URL {
        AppPaths.frameURL(clipID: id, index: 1).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("animation.mov")
    }

    static func hasMovie(id: String) -> Bool {
        FileManager.default.fileExists(atPath: movieURL(id: id).path)
    }

    /// For scrubbing, export and effects only. Continuous playback uses AVPlayerLayer.
    static func image(id: String, index: Int, fps: Double) -> NSImage? {
        if let image = NSImage(contentsOf: AppPaths.frameURL(clipID: id, index: index)) {
            return image
        }
        guard fps.isFinite, fps > 0, index > 0, hasMovie(id: id) else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movieURL(id: id)))
        generator.appliesPreferredTrackTransform = true
        generator.apertureMode = .cleanAperture
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let time = CMTime(seconds: Double(index - 1) / fps, preferredTimescale: 1_000_000_000)
        guard let cg = try? generator.copyCGImage(at: time, actualTime: nil) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

/// The desktop surface can retain its last visible player layer during a clip change.
@MainActor
final class AlphaVideoPlayback: NSObject {
    let surface = CALayer()
    private(set) var layer = AVPlayerLayer()
    private var outgoingLayer: AVPlayerLayer?
    private var outgoingTailID: String?
    private var previousFrameCount = 0
    var endpointsMatch: ((String, String) -> Bool)?
    private var readinessObservation: NSKeyValueObservation?
    private let holdsFrameBetweenClips: Bool
    private var player: AVPlayer?
    private let powerMonitor: PlaybackPowerMonitor
    private let playerFactory: () -> AVPlayer
    private let uptime: () -> TimeInterval
    private let maximumPlayerAge: TimeInterval
    private var playerCreatedAt: TimeInterval = 0
    private var resumeTime: TimeInterval = 0
    private var currentMovieURL: URL?
    var isSuspended: Bool { powerMonitor.isSuspended }
    private let movieURLForID: (String) -> URL
    private var id: String?
    private var previousFrame = 0
    private var fps = 24.0
    private var isSeeking = false
    private var seekTargetTime: TimeInterval = 0
    private var generation = 0
    private var shouldPlay = false
    private weak var output: AVPlayerItemVideoOutput?
    private var lastSnapshot: NSImage?
    private var loggedSnapshotFallback = false
    private let imageContext = CIContext(options: [.cacheIntermediates: false])

    func playbackTime(for id: String) -> TimeInterval? {
        guard self.id == id, player?.currentItem?.status != .failed else { return nil }
        if isSeeking { return seekTargetTime }
        guard !isSuspended, let player else { return resumeTime }
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? max(0, seconds) : 0
    }

    init(movieURLForID: @escaping (String) -> URL = { ClipMedia.movieURL(id: $0) },
         holdsFrameBetweenClips: Bool = false,
         powerMonitor: PlaybackPowerMonitor? = nil,
         playerFactory: @escaping () -> AVPlayer = { AVPlayer() },
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         maximumPlayerAge: TimeInterval = 30 * 60) {
        self.holdsFrameBetweenClips = holdsFrameBetweenClips
        self.movieURLForID = movieURLForID
        let powerMonitor = powerMonitor ?? .shared
        self.powerMonitor = powerMonitor
        self.playerFactory = playerFactory
        self.uptime = uptime
        self.maximumPlayerAge = maximumPlayerAge
        super.init()
        surface.addSublayer(layer)
        powerMonitor.changes.addObserver(self, selector: #selector(powerChanged),
                                        name: PlaybackPowerMonitor.didChange, object: powerMonitor)
        NotificationCenter.default.addObserver(self, selector: #selector(mediaChanged(_:)),
                                               name: .clipMediaDidChange, object: nil)
    }

    isolated deinit {
        powerMonitor.changes.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        releasePlayer()
    }

    var isActive: Bool { id != nil }

    @objc private func mediaChanged(_ notification: Notification) {
        guard let changedID = notification.object as? String, changedID == id else { return }
        stop()
    }

    @discardableResult
    func display(id: String, frame: Int, frameCount: Int, fps: Double,
                 playing: Bool = true, in host: NSView, rect: CGRect, preserveAspect: Bool = false, aspectRatio: CGFloat? = nil,
                 windowOriginChange: CGPoint = .zero) -> Bool {
        let changed = self.id != id
        let url = changed ? movieURLForID(id) : (currentMovieURL ?? movieURLForID(id))
        guard (!changed && currentMovieURL != nil || FileManager.default.fileExists(atPath: url.path)),
              fps.isFinite, fps > 0 else {
            stop()
            return false
        }
        host.wantsLayer = true

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if surface.superlayer !== host.layer { host.layer?.addSublayer(surface) }
        let wrapped = frame < previousFrame
        let renew = (changed || wrapped) && uptime() - playerCreatedAt >= maximumPlayerAge
        if changed, host.isHiddenOrHasHiddenAncestor, outgoingLayer != nil {
            discardOutgoingLayer()
            layer.removeAnimation(forKey: "clipFade")
            layer.opacity = 1
        }
        if holdsFrameBetweenClips, !host.isHiddenOrHasHiddenAncestor,
           changed || (playing && wrapped) || renew, player != nil,
           layer.isReadyForDisplay || outgoingLayer != nil {
            retainVisibleLayer(nextID: id, startsAtFirstFrame: frame == 1)
        }
        let previousSurfaceOrigin = surface.frame.origin
        if preserveAspect, let aspectRatio, aspectRatio.isFinite, aspectRatio > 0 {
            let width = min(rect.width, rect.height * aspectRatio)
            let height = width / aspectRatio
            layer.videoGravity = .resize
            surface.frame = CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2,
                                 width: width, height: height)
        } else {
            layer.videoGravity = preserveAspect ? .resizeAspect : .resize
            surface.frame = rect
        }
        layer.frame = surface.bounds
        if let outgoingLayer {
            // Keep the held image at its own calibrated size and desktop position.
            outgoingLayer.frame = outgoingLayer.frame.offsetBy(
                dx: previousSurfaceOrigin.x - surface.frame.minX - windowOriginChange.x,
                dy: previousSurfaceOrigin.y - surface.frame.minY - windowOriginChange.y
            )
        }
        CATransaction.commit()
        previousFrameCount = frameCount
        shouldPlay = playing && frame < frameCount
        let time = Double(max(0, frame - 1)) / fps
        let needsSeek = changed || wrapped || (!playing && frame != previousFrame)
            || (frame == frameCount && previousFrame != frameCount)
        self.id = id
        self.fps = fps
        currentMovieURL = url
        if isSuspended {
            if needsSeek { resumeTime = time }
            previousFrame = frame
            return true
        }
        if renew, player != nil { releasePlayer() }
        let install = changed || player == nil
        if install {
            installItem(url: url)
        }
        guard let player else { return false }
        if player.currentItem?.status == .failed {
            NSLog("DesktopPet playback failed clip=%@ revision=%ld", id, generation)
            stop()
            return false
        }
        if needsSeek || install {
            seek(to: time)
        } else if !shouldPlay {
            player.pause()
        } else if !isSeeking && player.rate == 0 {
            player.play()
        }
        previousFrame = frame
        return true
    }

    private func retainVisibleLayer(nextID: String, startsAtFirstFrame: Bool) {
        readinessObservation = nil
        player?.pause()
        player?.currentItem?.cancelPendingSeeks()
        NSLog("DesktopPet playback handoff clip=%@ next=%@ revision=%ld", id ?? "-", nextID, generation)
        forgetSnapshot()
        if let outgoingLayer, layer.animation(forKey: "clipFade") != nil {
            // A rapid skip can interrupt a dissolve. Keep its more visible frame.
            let oldOpacity = outgoingLayer.presentation()?.opacity ?? 1
            let newOpacity = layer.presentation()?.opacity ?? 0
            if newOpacity >= oldOpacity { discardOutgoingLayer() }
        }
        if outgoingLayer == nil {
            outgoingLayer = layer
            outgoingTailID = previousFrame == previousFrameCount ? id : nil
        } else {
            layer.removeFromSuperlayer()
            layer.player = nil
        }
        outgoingLayer?.removeAnimation(forKey: "clipFade")
        outgoingLayer?.opacity = 1
        player = nil

        let crossfade = startsAtFirstFrame && outgoingTailID.map { endpointsMatch?($0, nextID) == true } == true
        let incoming = AVPlayerLayer()
        incoming.opacity = 0
        surface.addSublayer(incoming)
        layer = incoming
        readinessObservation = incoming.observe(\.isReadyForDisplay, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self, self.layer === observed, observed.isReadyForDisplay else { return }
                if crossfade {
                    self.beginCrossfade(to: observed)
                } else {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.discardOutgoingLayer()
                    observed.opacity = 1
                    CATransaction.commit()
                }
            }
        }
    }

    private func beginCrossfade(to incoming: AVPlayerLayer) {
        guard let outgoingLayer, incoming.opacity == 0 else { return }
        readinessObservation = nil
        let duration = min(0.30, max(0.12, 6 / fps))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak incoming, weak outgoingLayer] in
            Task { @MainActor in
                guard let self, self.layer === incoming, self.outgoingLayer === outgoingLayer else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.discardOutgoingLayer()
                CATransaction.commit()
            }
        }
        // Sum premultiplied colors and alpha. Source-over would modulate the
        // outgoing edge a second time, even when both frames are identical.
        incoming.compositingFilter = CIFilter(name: "CIAdditionCompositing")
        for target in [outgoingLayer, incoming] {
            let fade = CABasicAnimation(keyPath: "opacity")
            let end: Float = target === incoming ? 1 : 0
            fade.fromValue = 1 - end
            fade.toValue = end
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            target.opacity = end
            target.add(fade, forKey: "clipFade")
        }
        CATransaction.commit()
    }

    private func discardOutgoingLayer() {
        layer.compositingFilter = nil
        readinessObservation = nil
        outgoingLayer?.removeFromSuperlayer()
        outgoingLayer?.player = nil
        outgoingLayer = nil
        outgoingTailID = nil
    }

    private func forgetSnapshot() {
        loggedSnapshotFallback = false
        output = nil
        lastSnapshot = nil
    }

    private func installItem(url: URL) {
        generation += 1
        isSeeking = false
        forgetSnapshot()
        player?.currentItem?.cancelPendingSeeks()
        if player == nil {
            let player = playerFactory()
            player.isMuted = true
            player.actionAtItemEnd = .pause
            player.automaticallyWaitsToMinimizeStalling = false
            self.player = player
            playerCreatedAt = uptime()
            layer.player = player
        }
        let item = AVPlayerItem(url: url)
        // Configure the desktop surface before AVPlayer starts decoding. The item
        // owns its output through crossfades, including while its last frame is held.
        if holdsFrameBetweenClips {
            let capture = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            item.add(capture)
            output = capture
            NSLog("DesktopPet playback install clip=%@ revision=%ld", id ?? "-", generation)
        }
        player?.replaceCurrentItem(with: item)
    }

    private func seek(to seconds: TimeInterval) {
        guard let player else { return }
        generation += 1
        let revision = generation
        lastSnapshot = nil
        player.currentItem?.cancelPendingSeeks()
        isSeeking = true
        seekTargetTime = seconds
        resumeTime = seconds
        player.pause()
        let time = CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, revision == self.generation, !self.isSuspended else { return }
                self.isSeeking = false
                if finished && self.shouldPlay { self.player?.play() }
            }
        }
    }

    private func releasePlayer() {
        layer.removeAnimation(forKey: "clipFade")
        discardOutgoingLayer()
        layer.opacity = 1
        generation += 1
        isSeeking = false
        player?.pause()
        player?.currentItem?.cancelPendingSeeks()
        if holdsFrameBetweenClips, player != nil {
            NSLog("DesktopPet playback release revision=%ld", generation)
        }
        let retiredItem = player?.currentItem
        layer.player = nil
        player?.replaceCurrentItem(with: nil)
        if let output { retiredItem?.remove(output) }
        forgetSnapshot()
        player = nil
    }

    @objc private func powerChanged() {
        if isSuspended {
            if isSeeking { resumeTime = seekTargetTime }
            else if let seconds = player?.currentTime().seconds, seconds.isFinite {
                resumeTime = max(0, seconds)
            }
            releasePlayer()
        } else if id != nil, let url = currentMovieURL {
            installItem(url: url)
            seek(to: resumeTime)
        }
    }

    func snapshot() -> NSImage? {
        guard let id, !isSuspended, let player else { return nil }
        if let buffer = output?.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil) {
            let image = CIImage(cvPixelBuffer: buffer)
            if let cg = imageContext.createCGImage(image, from: image.extent) {
                lastSnapshot = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
        if let lastSnapshot { return lastSnapshot }
        if !loggedSnapshotFallback {
            loggedSnapshotFallback = true
            NSLog("DesktopPet snapshot fallback clip=%@ frame=%ld", id, previousFrame)
        }
        let fallback = ClipMedia.image(id: id, index: max(1, previousFrame), fps: fps)
        lastSnapshot = fallback
        return fallback
    }

    func pause() {
        shouldPlay = false
        player?.pause()
    }

    func stop() {
        shouldPlay = false
        releasePlayer()
        surface.removeFromSuperlayer()
        id = nil
        currentMovieURL = nil
        previousFrame = 0
        resumeTime = 0
    }
}
