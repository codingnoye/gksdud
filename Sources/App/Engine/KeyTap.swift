import AppKit
import Carbon

// The event tap that catches the Korean/English key and the Space combinations, and the pulses that switch.

// Tracks only the reserved function key; never reads or stores typed text.
struct PressGate {
    var held: Set<Int64> = []
    mutating func handle(code: Int64, down: Bool, repeatKey: Bool, active: Bool, target: Int64) -> (consume: Bool, switchNow: Bool) {
        if !down { return (held.remove(code) != nil, false) }
        if held.contains(code) { return (true, false) }
        guard active, code == target, !repeatKey else { return (false, false) }
        held.insert(code)
        return (true, !repeatKey)
    }
}

// Claims a Space that starts a chosen combination, with its repeats and release,
// even if the modifier is let go first. Never reads or stores typed text.
struct SpaceComboGate {
    var held = false
    // Shift also types capitals, so a Space after other keys under the same Shift is typed, not a combination.
    var typedWithShift = false
    mutating func note(type: CGEventType, code: Int64, flags: CGEventFlags) {
        if !flags.contains(.maskShift) { typedWithShift = false }
        else if type == .keyDown && code != Int64(kVK_Space) { typedWithShift = true }
    }
    // `guarded` off, Shift + Space switches whatever was typed under that Shift.
    mutating func handle(down: Bool, repeatKey: Bool, flags: CGEventFlags, chosen: [UInt64], guarded: Bool = true) -> (consume: Bool, switchNow: Bool) {
        if repeatKey { return (down && held, false) }
        if !down { defer { held = false }; return (held, false) }
        // A fresh press, even after a release missed while the tap was disabled.
        held = (spaceCombo(flags: flags).map(chosen.contains) ?? false) && !(guarded && typedWithShift && flags.contains(.maskShift))
        return (held, held)
    }
}

// Only the reserved function key is synthesized. Text keys are never buffered.
func nativeSwitchPulse(from event: CGEvent, marker: Int64) -> (CGEvent, CGEvent)? {
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    guard event.type == .keyDown, targets.contains(where: { Int64($0.keyCode) == code }),
          let down = event.copy(), let up = event.copy() else { return nil }
    down.type = .keyDown; up.type = .keyUp
    for pulse in [down, up] {
        // Strip held modifiers, but preserve the function-key identity flags. Caps Lock is added as it goes.
        // macOS may normalize F19's shortcut mask to SecondaryFn (0x800000).
        pulse.flags = event.flags.intersection([.maskSecondaryFn, .maskNumericPad])
        pulse.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        pulse.setIntegerValueField(.eventSourceUserData, value: marker)
    }
    return (down, up)
}
// A Space combination has no F-key event to copy; a new one carries the flags macOS gives F-keys.
func nativeSwitchPulse(keyCode: Int, marker: Int64) -> (CGEvent, CGEvent)? {
    CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true).flatMap { nativeSwitchPulse(from: $0, marker: marker) }
}
// The flags of a key this app posts, with Caps Lock as it is then.
func capsFlags(_ flags: CGEventFlags, caps: Bool) -> CGEventFlags { caps ? flags.union(.maskAlphaShift) : flags.subtracting(.maskAlphaShift) }

// The last switch pulse until macOS acts on it; a second pulse meanwhile would switch back.
struct SentSwitch {
    let from: String
    let at: TimeInterval
    func inFlight(now: TimeInterval, language: String) -> Bool { now - at < 0.5 && language == from }
}

extension AppDelegate {
    func stopKeyTap() {
        appSourceFocus.cancel()
        cancelSourceSwitch()
        optionInput.cancel()
        cancelCapsRestore()
        englishCaps.reset()
        cancelLongPress()
        longPress = LongPressState()
        if let source = keyTapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap = keyTap { CFMachPortInvalidate(tap) }
        releaseHeldKeys()
        keyTapSource = nil; keyTap = nil; pressGate.held.removeAll(); nativeRemote = NativeRemoteGate(); spaceGate = SpaceComboGate()
        sourceKeyGate.held.removeAll(); observedCaps = nil; backquote.reset(); loneCommand = LoneCommandGate(); remoteControlled = false
        telegramComposition.reset()
    }
    func ensureKeyTap() {
        defer { updateRemoteHold() }
        guard AXIsProcessTrusted() else { stopKeyTap(); updatePressAccess(); return }
        // Paused, nothing is caught; resuming starts again from the keyboard as it is then.
        if let tap = keyTap, !CFMachPortIsValid(tap) || engine.paused { stopKeyTap() }
        syncCapsPreservation()
        // ESC shares the long-press transition, so it runs while either is on.
        if !engine.active || !engine.longPressCapsLock && !engine.escapeToEnglish { cancelLongPress() }
        guard engine.active, !engine.paused, keyTap == nil else { updatePressAccess(); return }
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue) | (CGEventMask(1) << CGEventType.keyUp.rawValue) | (CGEventMask(1) << CGEventType.flagsChanged.rawValue) | (CGEventMask(1) << CGEventType.leftMouseDown.rawValue) | (CGEventMask(1) << CGEventType.rightMouseDown.rawValue) | (CGEventMask(1) << CGEventType.otherMouseDown.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<AppDelegate>.fromOpaque(info).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    owner.cancelLongPress()
                    owner.optionInput.cancel()
                    // A lock change may have gone by meanwhile.
                    owner.observedCaps = nil
                    // Retain owned physical key-ups to avoid an extra native release.
                    if let tap = owner.keyTap { CGEvent.tapEnable(tap: tap, enable: true) }
                    return Unmanaged.passUnretained(event)
                }
                // Keys this app posts again, such as ones held while a switch landed, act only once.
                let ours = event.getIntegerValueField(.eventSourceUserData) == owner.nativePulseMarker
                if !ours && owner.sourceDiscardedKeys.consumes(event) { return nil }
                if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown { owner.sourceMouseDown(); owner.telegramComposition.reset() }
                if !ours && type != .keyUp && owner.watchesRemoteInput { owner.noteRemoteInput(event, type: type) }
                if !ours && (type == .keyDown || type == .flagsChanged) {
                    owner.spaceGate.note(type: type, code: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags)
                    // Modifier events carry the lock, also a change no key made. A Caps Lock press right after a lock set by
                    // software sends none, so keys catch it too, the switch key before its pulse. Only the HID system's own
                    // events (no posting process): keystrokes other apps post leave the lock out.
                    if event.getIntegerValueField(.eventSourceUnixProcessID) == 0 {
                        owner.observeCaps(event.flags.contains(.maskAlphaShift),
                            capsKey: type == .flagsChanged && event.getIntegerValueField(.keyboardEventKeycode) == 57)
                    }
                }
                // Before Option input, which would otherwise type Option+Space. While it replays
                // queued strokes, a combination waits in its queue to keep the order.
                if (type == .keyDown || type == .keyUp) && !ours && !owner.optionInput.busy && owner.handleSpaceCombo(event) { return nil }
                if owner.optionInput.handle(event, mode: owner.specialMode, active: owner.engine.active) { return nil }
                // Only the event is checked here. ESC goes on to the app, and the input source is read right after.
                if plainEscape(type: type, code: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags,
                               repeated: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
                    && !ours && owner.engine.active && owner.engine.escapeToEnglish {
                    let caps = event.flags.contains(.maskAlphaShift)
                    DispatchQueue.main.async { [weak owner] in owner?.switchToLowercaseEnglish(caps: caps) }
                }
                if type == .flagsChanged {
                    // Caps Lock on the lock screen is for the password there. Back in English, followCapsLock takes the lock as left.
                    if owner.capsPreservationActive && event.getIntegerValueField(.keyboardEventKeycode) == 57 && !owner.engine.sessionAway() {
                        let source = owner.currentSource
                        owner.englishCaps.capsKeyChanged(english: source?.language.hasPrefix("en") == true,
                            actual: event.flags.contains(.maskAlphaShift), korean: owner.showsEnglishCase(source))
                    }
                    return Unmanaged.passUnretained(event)
                }
                guard type == .keyDown || type == .keyUp else { return Unmanaged.passUnretained(event) }
                if ours { return Unmanaged.passUnretained(event) }
                let code = event.getIntegerValueField(.keyboardEventKeycode)
                let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                // Keys typed before a switch with selections lands wait for it, so they reach the source it lands on.
                if owner.holdKeys && code != Int64(owner.engine.target.keyCode) && owner.sourceKeyTarget(code) == nil
                    && !owner.pressGate.held.contains(code) && !owner.sourceKeyGate.held.contains(code) && owner.longPress.key != code {
                    if owner.holdKey(event) { return nil }
                }
                owner.swapBackquote(event)
                // A source's key's F-key only switches, on press like the Korean/English key.
                if owner.takesSourceKey(code) {
                    let decision = owner.sourceKeyGate.handle(code: code, down: type == .keyDown, repeatKey: repeated, active: true, target: code)
                    if decision.switchNow, let id = owner.sourceKeyTarget(code) { _ = owner.switchToKeySource(id, key: event) }
                    return decision.consume ? nil : Unmanaged.passUnretained(event)
                }
                if owner.passesNatively(event, code: code, down: type == .keyDown, repeated: repeated) { return Unmanaged.passUnretained(event) }
                // In Telegram, Return with a Hangul composition open goes again after arrows that commit it (Labs.swift).
                if owner.engine.active && type == .keyDown && owner.engine.telegramEnter
                    && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == TelegramEnter.bundleID,
                   let pulse = owner.telegramComposition.handle(event, korean: owner.currentLanguage.hasPrefix("ko"), marker: owner.nativePulseMarker) {
                    for stroke in pulse { stroke.post(tap: .cghidEventTap) }
                    return nil
                }
                if owner.engine.active && type == .keyDown && !repeated && code == Int64(owner.engine.target.keyCode) {
                    owner.tapTargetDown = ProcessInfo.processInfo.systemUptime
                    owner.rememberCapsBeforeSwitch(event)
                }
                if owner.longPress.key == code {
                    if type == .keyUp { owner.finishLongPress(code: code) }
                    return nil
                }
                if owner.engine.active && owner.engine.longPressCapsLock && type == .keyDown && !repeated
                    && code == Int64(owner.engine.target.keyCode) && !owner.pressGate.held.contains(code) {
                    if owner.startLongPress(event: event) { return nil }
                    return Unmanaged.passUnretained(event)
                }
                let active = owner.engine.active
                // Allocate before claiming the press, so failure falls back to the original shortcut.
                var pulse: (CGEvent, CGEvent)?
                if active && type == .keyDown && !repeated && !owner.pressGate.held.contains(code)
                    && code == Int64(owner.engine.target.keyCode) {
                    pulse = nativeSwitchPulse(from: event, marker: owner.nativePulseMarker)
                    guard pulse != nil else { return Unmanaged.passUnretained(event) }
                }
                let decision = owner.pressGate.handle(code: code, down: type == .keyDown,
                    repeatKey: repeated, active: active, target: Int64(owner.engine.target.keyCode))
                if decision.switchNow, let pulse {
                    // Re-enter before system hotkey handling, not downstream of the session tap.
                    // The marker bypass above lets both pulses through without another switch.
                    // This switch path only posts the reserved F-key.
                    owner.switchHangul(pulse)
                }
                return decision.consume ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { updatePressAccess(); return }
        keyTap = tap
        keyTapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), keyTapSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        updatePressAccess()
    }
    // With Universal Control in front, the keys go to another Mac. Only with a keyboard mapped here: others have nothing to
    // carry the lock there, and Input Monitoring would be asked for nothing.
    func updateRemoteHold() {
        remoteHold.update(enabled: engine.active && !engine.paused && engine.longPressCapsLock && engine.accessibilityTrusted()
            && engine.keyboards.result.applied > 0)
    }
    // True when the Space belongs to a chosen combination and must reach neither apps nor system shortcuts.
    func handleSpaceCombo(_ event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Space) else { return false }
        // The keyboard the Space came from has its own keys.
        let sender = RemoteKeyboards.senderField.map { UInt64(bitPattern: event.getIntegerValueField($0)) }
        // A keyboard left out keeps the sources' combinations too, as it does their single keys.
        let chosen = engine.combos(sender: sender == 0 ? nil : sender)
        let own = engine.keyboards.leftOut(sender: sender) ? [:] : sourceCombos(besides: chosen)
        let decision = spaceGate.handle(down: event.type == .keyDown, repeatKey: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            flags: event.flags, chosen: chosen + own.keys, guarded: engine.shiftSpaceGuard)
        if decision.switchNow, let id = spaceCombo(flags: event.flags).flatMap({ own[$0] }) {
            guard switchToKeySource(id, key: event) else { spaceGate.held = false; return false }
        } else if decision.switchNow {
            // Without a pulse, give the Space back instead of swallowing it.
            guard let pulse = nativeSwitchPulse(keyCode: engine.target.keyCode, marker: nativePulseMarker) else { spaceGate.held = false; return false }
            rememberCapsBeforeSwitch(event)
            switchHangul(pulse)
        }
        return decision.consume
    }
    // The previous-source shortcut needs macOS's input switcher running; the next-source one does not.
    func wakeInputSwitcher(for pulse: (CGEvent, CGEvent), waiting: Bool) {
        if pulse.0.getIntegerValueField(.keyboardEventKeycode) == Int64(engine.target.keyCode) { inputSwitcher.wake(waiting: waiting) }
    }
    func postSwitchPulse(_ pulse: (CGEvent, CGEvent)) {
        wakeInputSwitcher(for: pulse, waiting: true)
        noteSwitchSent()
        // Notices from here on are this switch's, not those of a next-source shortcut sent before.
        nextSent = nil
        // With the lock as it is now, not as when its key went down: the session takes the lock from posted events, and a
        // pulse read as off made restoring the case set the lock again mid-switch, which switched back.
        let caps = currentCaps
        for event in [pulse.0, pulse.1] { event.flags = capsFlags(event.flags, caps: caps) }
        pulse.0.post(tap: .cghidEventTap); pulse.1.post(tap: .cghidEventTap)
    }
    // Only ESC asks, so the input source is read only while it is on.
    func noteSwitchSent() {
        guard engine.escapeToEnglish else { return }
        sentSwitch = SentSwitch(from: currentLanguage, at: ProcessInfo.processInfo.systemUptime)
    }
    func switchInFlight(from language: String) -> Bool { sentSwitch?.inFlight(now: ProcessInfo.processInfo.systemUptime, language: language) == true }
}
