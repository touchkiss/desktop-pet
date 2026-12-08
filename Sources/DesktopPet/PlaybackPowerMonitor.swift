import AppKit
import DesktopPetCore

/// Register once with the workspace's own center, including while no surface plays.
@MainActor
final class PlaybackPowerMonitor: NSObject {
    static let shared = PlaybackPowerMonitor(notificationCenter: NSWorkspace.shared.notificationCenter)
    static let lockDidChange = Notification.Name("DesktopPet.screenLockDidChange")
    static let didChange = Notification.Name("DesktopPet.playbackPowerDidChange")
    let changes = NotificationCenter()
    private var state = PlaybackSuspensionState()
    private let notificationCenter: NotificationCenter
    private let distributedCenter: NotificationCenter
    private static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    private static let screenUnlocked = Notification.Name("com.apple.screenIsUnlocked")

    var isSuspended: Bool { state.isSuspended }
    private(set) var isLocked = false

    init(notificationCenter: NotificationCenter,
         distributedCenter: NotificationCenter = DistributedNotificationCenter.default()) {
        self.notificationCenter = notificationCenter
        self.distributedCenter = distributedCenter
        super.init()
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            notificationCenter.addObserver(self, selector: #selector(powerChanged(_:)), name: name, object: nil)
        }
        for name in [Self.screenLocked, Self.screenUnlocked] {
            distributedCenter.addObserver(self, selector: #selector(powerChanged(_:)), name: name, object: nil)
        }
    }

    deinit {
        notificationCenter.removeObserver(self)
        distributedCenter.removeObserver(self)
    }

    @objc private func powerChanged(_ note: Notification) {
        let reason: PlaybackSuspensionState.Reason
        let sleeping: Bool
        switch note.name {
        case NSWorkspace.willSleepNotification: reason = .system; sleeping = true
        case NSWorkspace.didWakeNotification: reason = .system; sleeping = false
        case NSWorkspace.screensDidSleepNotification: reason = .display; sleeping = true
        case NSWorkspace.screensDidWakeNotification: reason = .display; sleeping = false
        case Self.screenLocked: reason = .locked; sleeping = true
        case Self.screenUnlocked: reason = .locked; sleeping = false
        default: return
        }
        let lockChanged = reason == .locked && isLocked != sleeping
        if lockChanged { isLocked = sleeping }
        let suspensionChanged = state.setSleeping(sleeping, reason: reason)
        if lockChanged {
            changes.post(name: Self.lockDidChange, object: self)
        }
        if suspensionChanged {
            changes.post(name: Self.didChange, object: self)
        }
    }
}
