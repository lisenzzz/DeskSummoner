import AppKit
import Carbon

/// One registration owner; never discards a working shortcut just to test a candidate.
final class HotkeyManager {
    private static let signature: OSType = 0x53504435
    private let onPress: () -> Void
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var currentID: UInt32 = 0
    private var nextID: UInt32 = 1
    private var pressed = false
    private var suppressUntil = Date.distantPast
    private(set) var current: HotkeyConfig?
    private(set) var registrationStatus: OSStatus = OSStatus(-1)
    private(set) var lastAttemptStatus: OSStatus = OSStatus(-1)
    private(set) var carbonEventCount = 0
    private(set) var dispatchCount = 0
    private(set) var lastTrigger = "none"
    var onRecordingPress: (() -> Void)?
    var isRecording = false {
        didSet {
            // Releasing a just-recorded chord must not reopen the picker.
            if oldValue && !isRecording { suppressUntil = Date().addingTimeInterval(0.45) }
        }
    }

    init(onPress: @escaping () -> Void) {
        self.onPress = onPress
        var events = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let event = event, let data = data else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(data).takeUnretainedValue()
            return manager.handle(event)
        }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        registrationStatus = result
        lastAttemptStatus = result
    }

    /// Register first, commit only on success. Different IDs distinguish any stale events.
    @discardableResult
    func register(_ config: HotkeyConfig) -> OSStatus {
        if config == current, ref != nil { lastAttemptStatus = noErr; return noErr }
        guard handler != nil else {
            lastAttemptStatus = registrationStatus
            return registrationStatus
        }
        guard case .success = HotkeyValidator.validate(config) else {
            lastAttemptStatus = OSStatus(paramErr)
            if ref == nil { registrationStatus = OSStatus(paramErr) }
            return OSStatus(paramErr)
        }
        let candidateID = nextID
        nextID &+= 1
        var candidate: EventHotKeyRef?
        let result = RegisterEventHotKey(config.keyCode, config.carbonModifiers,
            EventHotKeyID(signature: Self.signature, id: candidateID),
            GetApplicationEventTarget(), 0, &candidate)
        lastAttemptStatus = result
        guard result == noErr, let newRef = candidate else {
            if ref == nil { registrationStatus = result == noErr ? OSStatus(paramErr) : result }
            return result == noErr ? OSStatus(paramErr) : result
        }
        if let oldRef = ref { UnregisterEventHotKey(oldRef) }
        ref = newRef; current = config; currentID = candidateID; pressed = false
        registrationStatus = noErr
        return noErr
    }

    func matchesRegistered(_ event: NSEvent) -> Bool {
        guard let config = current else { return false }
        return config.keyCode == UInt32(event.keyCode) &&
            config.carbonModifiers == HotkeyConfig.carbonModifiers(from: event.modifierFlags)
    }

    private func handle(_ event: EventRef) -> OSStatus {
        var id = EventHotKeyID()
        let status = GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                                       nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
        guard status == noErr, id.signature == Self.signature, id.id == currentID, ref != nil else {
            return OSStatus(eventNotHandledErr)
        }
        if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
            pressed = false
            return noErr
        }
        carbonEventCount += 1
        guard !pressed else { return noErr }
        pressed = true
        if isRecording {
            lastTrigger = "carbon-recording"
            onRecordingPress?()
            return noErr
        }
        guard Date() >= suppressUntil else { lastTrigger = "carbon-suppressed"; return noErr }
        dispatchCount += 1; lastTrigger = "carbon"
        onPress()
        return noErr
    }

    func stop() {
        if let ref = ref { UnregisterEventHotKey(ref) }
        if let handler = handler { RemoveEventHandler(handler) }
        ref = nil; handler = nil; current = nil
    }

    deinit { stop() }
}
