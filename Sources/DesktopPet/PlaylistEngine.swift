import Foundation
import DesktopPetCore

enum OneShotCancellationReason {
    case replacedByPlayback
    case stopped
    case requestedRestore
    case sourceInvalidated
}

@MainActor
final class PlaylistEngine {
    private(set) var currentClipID: String?
    private(set) var currentFrameIndex: Int = 1

    /// Delivers completed playback mutations without a separate polling timer.
    var onFrameChanged: (() -> Void)?
    /// Native video clock when available; legacy sequences retain timer-based advancement.
    var playbackTimeProvider: ((String) -> TimeInterval?)?
    var playbackIsSuspended: (() -> Bool)?

    private weak var store: LibraryStore?
    private var timer: Timer?
    private var timerSuspended = false
    private var recentIDs: [String] = []

    /// When true, stay on the last frame until `resumeAfterHold(playNext:)` is called.
    private var holdingAtEnd = false
    private var endingSoonFired = false
    private var oneShotState = OneShotPlaybackState()
    private var oneShotCompletionHandler: (() -> Void)?
    private var oneShotCancellationHandler: ((OneShotCancellationReason) -> Void)?
    private var playbackRevision: UInt = 0
    private var timerRevision: UInt = 0

    /// True only while a cursor-interaction clip is replacing a held ordinary clip.
    var isPlayingOneShot: Bool {
        oneShotState.isActive
    }

    /// Called when a clip reaches its last frame. Return `true` to advance immediately,
    /// or `false` to hold on the last frame (caller must later call `resumeAfterHold`).
    var clipFinishedHandler: ((String?) -> Bool)?

    /// Called ONCE per clip pass when remaining play time drops below
    /// `endingSoonLeadTime` (argument = seconds actually remaining). Lets a
    /// teleport start its vanish effect while the clip is still moving.
    var clipEndingSoonHandler: ((TimeInterval) -> Void)?
    var endingSoonLeadTime: TimeInterval = 0.75

    func attach(store: LibraryStore) {
        defer { onFrameChanged?() }
        self.store = store
        if currentClipID == nil {
            advancePlaybackRevision()
            currentClipID = store.state.playableClips.first?.id
            currentFrameIndex = 1
        }
        restartTimer()
    }

    func restartTimer() {
        invalidateTimer()
        holdingAtEnd = false
        endingSoonFired = false
        guard !timerSuspended,
              let store,
              let id = currentClipID,
              let clip = store.clip(id: id),
              clip.frameCount > 0,
              clip.fps.isFinite,
              clip.fps > 0 else {
            return
        }
        let interval = 1.0 / clip.fps
        guard interval.isFinite, interval > 0 else { return }

        let revision = timerRevision
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick(timerRevision: revision)
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func suspendTimer() {
        timerSuspended = true
        invalidateTimer()
    }

    func resumeTimer() {
        timerSuspended = false
        restartTimer()
    }

    func playClip(id: String) {
        playClip(id: id, notifyingObservers: true)
    }

    func playClip(id: String, notifyingObservers: Bool) {
        defer { onFrameChanged?() }
        let requestRevision = advancePlaybackRevision()
        cancelOneShot(reason: .replacedByPlayback)
        guard PlaybackRevisionPolicy.shouldAccept(
            expected: requestRevision,
            current: playbackRevision
        ) else {
            return
        }
        holdingAtEnd = false
        currentClipID = id
        currentFrameIndex = 1
        remember(id)
        store?.recordPlay(id: id)
        restartTimer()
        if notifyingObservers {
            NotificationCenter.default.post(name: .playbackDidChange, object: id)
        }
    }

    /// Replaces an active clip-end hold with one cursor-interaction pass.
    /// Reserve a compatible ordinary clip for the visible return.
    @discardableResult
    func playHeldCursorInteraction(
        id: String,
        completion: @escaping () -> Void = {},
        cancellation: @escaping (OneShotCancellationReason) -> Void = { _ in }
    ) -> Bool {
        defer { onFrameChanged?() }
        guard holdingAtEnd,
              let store,
              let clip = store.clip(id: id),
              clip.tags.contains(ClipTag.cursorInteraction),
              clip.frameCount > 0,
              clip.fps.isFinite,
              clip.fps > 0 else {
            return false
        }
        let interval = 1.0 / clip.fps
        guard interval.isFinite, interval > 0 else { return false }

        guard let preferredReturnID = pickNext(after: clip, store: store) else { return false }
        let requestRevision = advancePlaybackRevision()
        cancelOneShot(reason: .replacedByPlayback)
        guard PlaybackRevisionPolicy.shouldAccept(
            expected: requestRevision,
            current: playbackRevision
        ) else {
            return false
        }
        holdingAtEnd = false
        endingSoonFired = false
        oneShotState.start(interactionID: id, preferredReturnID: preferredReturnID)
        oneShotCompletionHandler = completion
        oneShotCancellationHandler = cancellation
        currentClipID = id
        currentFrameIndex = 1
        store.recordPlay(id: id)
        restartTimer()
        NotificationCenter.default.post(name: .playbackDidChange, object: id)
        return PlaybackRevisionPolicy.shouldAccept(
            expected: requestRevision,
            current: playbackRevision
        ) && oneShotState.isActive && currentClipID == id
    }

    /// Start playing from the first item in the current playable set.
    func playFromQueueStart() {
        guard let first = store?.state.playableClips.first?.id else { return }
        playClip(id: first)
    }

    func stop() {
        defer { onFrameChanged?() }
        let requestRevision = advancePlaybackRevision()
        cancelOneShot(reason: .stopped)
        guard PlaybackRevisionPolicy.shouldAccept(
            expected: requestRevision,
            current: playbackRevision
        ) else {
            return
        }
        invalidateTimer()
        currentClipID = nil
        currentFrameIndex = 1
        holdingAtEnd = false
        endingSoonFired = false
        NotificationCenter.default.post(name: .playbackDidChange, object: nil)
    }

    /// Cancels an interrupted one-shot and restores its best valid ordinary target.
    func cancelOneShotAndRestore(
        reason: OneShotCancellationReason = .requestedRestore
    ) {
        guard let resolution = oneShotState.finish(
            availableOrdinaryIDs: store?.state.playableClips.map(\.id) ?? []
        ) else {
            return
        }
        let cancellation = oneShotCancellationHandler
        oneShotCompletionHandler = nil
        oneShotCancellationHandler = nil
        let cancellationRevision = playbackRevision
        cancellation?(reason)
        guard PlaybackRevisionPolicy.shouldAccept(
            expected: cancellationRevision,
            current: playbackRevision
        ) else {
            return
        }
        playOneShotResolution(resolution)
    }

    /// Select against the current queue and the visibility at the point the hold is released.
    func resumeAfterHold(playNext: Bool = true, whileHidden: Bool = false) {
        defer { onFrameChanged?() }
        guard holdingAtEnd else { return }
        holdingAtEnd = false
        guard playNext else {
            advancePlaybackRevision()
            currentFrameIndex = 1
            endingSoonFired = false
            return
        }
        if let store, let id = currentClipID, let clip = store.clip(id: id),
           let next = pickNext(after: clip, store: store, whileHidden: whileHidden) {
            playClip(id: next)
        } else {
            advancePlaybackRevision()
            currentFrameIndex = 1
            endingSoonFired = false
        }
    }

    private func tick(timerRevision: UInt) {
        defer { onFrameChanged?() }
        guard PlaybackRevisionPolicy.shouldAccept(
            expected: timerRevision,
            current: self.timerRevision
        ) else {
            return
        }
        if playbackIsSuspended?() == true || holdingAtEnd { return }

        guard let store,
              let id = currentClipID,
              let clip = store.clip(id: id) else {
            if isPlayingOneShot {
                cancelOneShotAndRestore(reason: .sourceInvalidated)
                return
            }
            stop()
            return
        }

        if currentFrameIndex < clip.frameCount {
            if let time = playbackTimeProvider?(id), time.isFinite, time >= 0 {
                currentFrameIndex = min(clip.frameCount, max(1, Int(floor(time * clip.fps + 0.00001)) + 1))
            } else {
                currentFrameIndex += 1
            }
            if !isPlayingOneShot {
                notifyEndingSoonIfNeeded(clip: clip)
            }
            return
        }

        if isPlayingOneShot {
            completeOneShot()
            return
        }

        notifyEndingSoonIfNeeded(clip: clip)
        let next = pickNext(after: clip, store: store)
        let shouldAdvance = clipFinishedHandler?(next) ?? true
        if shouldAdvance {
            if let next {
                playClip(id: next)
            } else {
                currentFrameIndex = 1
                endingSoonFired = false
            }
        } else {
            holdingAtEnd = true
        }
    }

    private func notifyEndingSoonIfNeeded(clip: PetClip) {
        guard !endingSoonFired,
              clip.fps.isFinite,
              clip.fps > 0 else {
            return
        }
        let remaining = Double(clip.frameCount - currentFrameIndex) / clip.fps
        guard remaining <= endingSoonLeadTime else { return }
        endingSoonFired = true
        clipEndingSoonHandler?(max(0, remaining))
    }

    private func completeOneShot() {
        guard let store, let currentClipID, let interaction = store.clip(id: currentClipID) else { return }
        let compatible = store.state.playableClips.filter {
            TransitionMatcher.matches(from: interaction, to: $0, threshold: store.state.autoLinkThreshold)
        }
        guard let resolution = oneShotState.finish(availableOrdinaryIDs: compatible.map(\.id)) else {
            return
        }
        let completion = oneShotCompletionHandler
        oneShotCompletionHandler = nil
        oneShotCancellationHandler = nil
        let completionRevision = playbackRevision
        completion?()
        guard OneShotPlaybackState.shouldApplyCompletionResolution(
            completionRevision: completionRevision,
            currentPlaybackRevision: playbackRevision
        ) else {
            return
        }
        playOneShotResolution(resolution)
    }

    @discardableResult
    private func cancelOneShot(reason: OneShotCancellationReason) -> Bool {
        guard oneShotState.cancel() != nil else { return false }
        let cancellation = oneShotCancellationHandler
        oneShotCompletionHandler = nil
        oneShotCancellationHandler = nil
        cancellation?(reason)
        return true
    }

    @discardableResult
    private func advancePlaybackRevision() -> UInt {
        playbackRevision &+= 1
        return playbackRevision
    }

    private func invalidateTimer() {
        timerRevision &+= 1
        timer?.invalidate()
        timer = nil
    }

    private func playOneShotResolution(_ resolution: OneShotPlaybackState.Resolution) {
        switch resolution {
        case let .play(id):
            playClip(id: id)
        case .stop:
            stop()
        }
    }

    func pickNext(after clip: PetClip, store: LibraryStore, whileHidden: Bool = false) -> String? {
        let queue = store.state.playableClips
        // Rotate before filtering so sequential mode still starts after the current clip.
        let start = queue.firstIndex { $0.id == clip.id }.map { $0 + 1 } ?? 0
        let candidates = (queue[start...] + queue[..<start]).filter {
            $0.id != clip.id && (whileHidden || TransitionMatcher.matches(
                from: clip, to: $0, threshold: store.state.autoLinkThreshold
            ))
        }
        guard !candidates.isEmpty else { return nil }
        switch store.state.playbackMode {
        case .sequential:
            return candidates.first?.id
        case .random:
            let fresh = candidates.filter { !recentIDs.suffix(2).contains($0.id) }
            return (fresh.isEmpty ? candidates : fresh).randomElement()?.id
        case .graph:
            let links = Set(clip.nextClipIDs)
            if let linked = candidates.filter({ links.contains($0.id) }).randomElement() {
                return linked.id
            }
            return candidates.max { TransitionMatcher.score(from: clip, to: $0)
                < TransitionMatcher.score(from: clip, to: $1) }?.id
        }
    }

    private func remember(_ id: String) {
        recentIDs.append(id)
        if recentIDs.count > 8 {
            recentIDs.removeFirst(recentIDs.count - 8)
        }
    }
}
