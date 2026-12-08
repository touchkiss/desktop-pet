import Carbon.HIToolbox
import Foundation

/// Carbon delivers both global bindings to the same application event target.
final class GlobalHotKey {
    private static var nextID: UInt32 = 0
    private static let signature: OSType = 0x4450_4554
    private let id: UInt32
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var isPressed = false
    private let callback: () -> Void

    init?(keyCode: UInt32, carbonModifiers: UInt32, exclusive: Bool = false, callback: @escaping () -> Void) {
        self.callback = callback
        Self.nextID &+= 1
        id = Self.nextID

        let events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let target = GetApplicationEventTarget()
        let status = InstallEventHandler(target, { _, event, userData -> OSStatus in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            let binding = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
            return binding.handle(event)
        }, events.count, events, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
        guard status == noErr else { return nil }

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        guard RegisterEventHotKey(keyCode, carbonModifiers, hotKeyID, target,
                                  exclusive ? UInt32(kEventHotKeyExclusive) : 0, &hotKeyRef) == noErr else {
            return nil
        }
    }

    private func handle(_ event: EventRef) -> OSStatus {
        var key = EventHotKeyID()
        guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
              key.signature == Self.signature, key.id == id else { return OSStatus(eventNotHandledErr) }
        let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
        if down && !isPressed {
            DispatchQueue.main.async { [weak self] in self?.callback() }
        }
        isPressed = down
        return noErr
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}
