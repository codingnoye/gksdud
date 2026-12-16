import AppKit
import Carbon
import IOKit

// Caps Lock: the English case kept across switches, the long press that turns it on or off, and ESC to lowercase English.

// This is an explicit user-selected threshold, not a claimed macOS default.
struct LongPressState {
    static let delay: TimeInterval = 0.5
    var key: Int64?
    var started: TimeInterval = 0
    var fired = false
    var cancelled = false
    mutating func begin(key: Int64, now: TimeInterval) {
        self.key = key; started = now; fired = false; cancelled = false
    }
    mutating func claimLong(now: TimeInterval) -> Bool {
        guard key != nil, !cancelled, !fired, now - started >= Self.delay else { return false }
        fired = true
        return true
    }
    mutating func release(key: Int64, now: TimeInterval) -> (owned: Bool, long: Bool) {
        guard self.key == key else { return (false, false) }
        let long = claimLong(now: now)
        self.key = nil
        return (true, long)
    }
    mutating func cancel() { cancelled = true }
}

// Logical English case survives the input method clearing the hardware Caps Lock bit.
// It is session-local: activation starts from the current keyboard state.
struct EnglishCapsState {
    private(set) var remembered: Bool?
    var switching = false { didSet { if !switching { intoEnglish = false } } }
    // A switch that started outside English is on its way there. The input method turns the lock off only on the way
    // into Korean, so a Caps Lock press meanwhile is the user's.
    private var intoEnglish = false
    mutating func enable(actual: Bool) { if remembered == nil { remembered = actual } }
    mutating func reset() { remembered = nil; switching = false }
    mutating func willSwitch(english: Bool, actual: Bool, longPress: Bool) {
        if remembered == nil || (english && !longPress && !switching) { remembered = actual }
        switching = true; intoEnglish = !english
    }
    // A press in Korean sets the English case too when `korean` (Caps Lock in Korean) is on.
    mutating func capsKeyChanged(english: Bool, actual: Bool, korean: Bool = false) {
        guard english || korean, !switching || intoEnglish else { return }
        remembered = actual
    }
    // A change only a key's flags showed, as after a Caps Lock press that sent no event of its own. English only and not
    // mid-switch, where the Korean input method turns the lock off by itself.
    mutating func lockSeen(english: Bool, actual: Bool) { if english && !switching { remembered = actual } }
    // A key from another Mac carries that Mac's keyboard lock, the case it types here whatever happened to the lock here.
    mutating func followSender(_ caps: Bool) { remembered = caps }
    // Other sources type their own letters with the lock off, as the Korean input method turns it off on the way in;
    // English gets its case back on the way out.
    func target(english: Bool) -> Bool? { english ? remembered : remembered.map { _ in false } }
    func beforeLongPress(actual: Bool, preserving: Bool) -> Bool { preserving ? (remembered ?? actual) : actual }
    mutating func committedLongPress(_ desired: Bool) { remembered = desired }
}

// Caps Lock in Korean keeps the lock on only here: 2-Set types Hangul whatever the lock. Other layouts are not checked.
let capsSafeKorean = "com.apple.inputmethod.Korean.2SetKorean"

func setCapsLock(_ enabled: Bool) throws {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
    guard service != IO_OBJECT_NULL else {
        throw NSError(domain: "gksdud", code: 20, userInfo: [NSLocalizedDescriptionKey: "Caps Lock 제어 장치를 찾지 못했습니다."])
    }
    defer { IOObjectRelease(service) }
    var connection: io_connect_t = 0
    let opened = IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection)
    guard opened == KERN_SUCCESS else {
        throw NSError(domain: "gksdud", code: Int(opened), userInfo: [NSLocalizedDescriptionKey: "Caps Lock 제어 연결에 실패했습니다."])
    }
    defer { IOServiceClose(connection) }
    // No readback: right after a change that took effect it can still report the old state. The restore checks after a
    // switch catch a change that did not.
    let result = IOHIDSetModifierLockState(connection, Int32(kIOHIDCapsLockState), enabled)
    guard result == KERN_SUCCESS else {
        throw NSError(domain: "gksdud", code: Int(result), userInfo: [NSLocalizedDescriptionKey: "Caps Lock 상태를 변경하지 못했습니다."])
    }
}

// ESC that may switch: modified ESC stays a shortcut, and a held one acts once.
func plainEscape(type: CGEventType, code: Int64, flags: CGEventFlags, repeated: Bool) -> Bool {
    type == .keyDown && code == Int64(kVK_Escape) && !repeated
        && flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
}

// ESC ends in English lowercase; false when it is already there. The ESC itself still reaches the app.
// In English, `upper` includes the case preservation restores, even before it has, and `switching` tells a switch still on its
// way from that source. Other input sources are left alone: the switch key only returns to the previous source.
func escapeNeedsEnglish(language: String, upper: Bool, switching: Bool) -> Bool {
    language.hasPrefix("ko") || language.hasPrefix("en") && (upper || switching)
}

// How a transition reaches English. A switch still on its way lands on the other source:
// from Korean it reaches English by itself, from English another one has to come back.
enum EnglishRoute { case now, awaitSwitch, sendSwitch }
func englishRoute(from language: String, switching: Bool) -> EnglishRoute {
    language.hasPrefix("en") ? (switching ? .sendSwitch : .now) : (switching ? .awaitSwitch : .sendSwitch)
}

extension AppDelegate {
    // The session's lock. It follows posted events and lags a change until its event passes, and a Caps Lock press right
    // after a lock set by software sends none.
    var actualCaps: Bool { CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift) }
    var currentCaps: Bool { observedCaps ?? actualCaps }
    var capsPreservationActive: Bool { engine.active && !engine.paused && engine.preserveCapsLock && AXIsProcessTrusted() }
    var koreanCapsActive: Bool { capsPreservationActive && engine.koreanCapsLock }
    // With Caps Lock in Korean, the lock shows the English case in Korean too.
    func showsEnglishCase(_ source: InputSourceIdentity?) -> Bool { source?.id == capsSafeKorean && engine.koreanCapsLock }
    // Once Caps Lock in Korean stops, the lock it kept on in Korean goes off, as the Korean input method turns it off
    // on the way in. Only a running tap kept it on.
    func releaseKoreanCaps() {
        guard keyTap != nil, !koreanCapsActive, currentSource?.id == capsSafeKorean, currentCaps else { return }
        try? setCapsLock(false)
    }
    // The English case preservation restores, even before it has.
    var rememberedUpper: Bool { capsPreservationActive && englishCaps.target(english: true) == true }
    func syncCapsPreservation() {
        if capsPreservationActive { englishCaps.enable(actual: currentCaps) }
        else { cancelCapsRestore(); englishCaps.reset() }
    }
    func cancelCapsRestore() {
        capsRestoreGeneration += 1
        capsRestoreTasks.forEach { $0.cancel() }
        capsRestoreTasks.removeAll()
    }
    // `key` is the key that switches, when there is one.
    func rememberCapsBeforeSwitch(_ key: CGEvent? = nil) {
        // A switch asked for by hand wins over the app's own source on its way.
        appSourceFocus.cancel()
        guard capsPreservationActive else { return }
        if let key, remoteKeyboards.sentFromOtherMac(key) { englishCaps.followSender(key.flags.contains(.maskAlphaShift)) }
        englishCaps.willSwitch(english: currentLanguage.hasPrefix("en"), actual: currentCaps,
            longPress: engine.longPressCapsLock)
        // Also settle if macOS does not change sources (for example, only one is enabled).
        scheduleCapsRestore()
    }
    func restoreEnglishCaps() {
        // The lock screen selects U.S. for itself; restoring there would start the password in the remembered case.
        guard !optionInput.busy, capsPreservationActive, pendingCapsState == nil, !engine.sessionAway() else { return }
        // With Caps Lock in Korean, Korean shows the English case as well; its input method turns Caps Lock off on the way in,
        // and other sources have it turned off here.
        let source = currentSource
        guard let desired = englishCaps.target(english: source?.language.hasPrefix("en") == true || showsEnglishCase(source)),
              currentCaps != desired else { return }
        do { try setCapsLock(desired); showSwitchError(nil, on: preserveCapsSwitch) }
        catch { showSwitchError(error.localizedDescription, on: preserveCapsSwitch) }
    }
    func scheduleCapsRestore() {
        cancelCapsRestore()
        guard capsPreservationActive else { return }
        englishCaps.switching = true
        let generation = capsRestoreGeneration
        // Input-source notification and the system's Caps reset can arrive in either order.
        // Bounded checks never replay text and are invalidated on subsequent transitions.
        // The Korean input method has turned Caps Lock off as late as 0.1 seconds after the notification. Only Caps Lock
        // in Korean restores it there, so only it waits that long; Caps Lock presses are ignored until the last check.
        let delays = showsEnglishCase(currentSource) ? [0.0, 0.05, 0.15, 0.3] : [0.0, 0.05, 0.15]
        for delay in delays {
            let task = DispatchWorkItem { [weak self] in
                guard let self, self.capsRestoreGeneration == generation, self.capsPreservationActive else { return }
                self.restoreEnglishCaps()
                if delay == delays.last { self.englishCaps.switching = false; self.capsRestoreTasks.removeAll() }
            }
            capsRestoreTasks.append(task)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
        }
    }
    func cancelLongPress() {
        longPressGeneration += 1
        longPressTimer?.cancel(); longPressTimer = nil
        capsConfirmationTimer?.cancel(); capsConfirmationTimer = nil
        pendingCapsState = nil
        englishAfterLanding = false
        longPress.cancel()
        longPressEvent = nil
        longPressOwner = nil
    }
    func startLongPress(event: CGEvent) -> Bool {
        guard let copy = event.copy(), let pulse = nativeSwitchPulse(from: event, marker: nativePulseMarker) else { return false }
        cancelLongPress()
        longPressEvent = copy
        longPressOwner = NSWorkspace.shared.frontmostApplication?.processIdentifier
        longPressInitialCaps = englishCaps.beforeLongPress(actual: currentCaps, preserving: capsPreservationActive)
        longPress.begin(key: event.getIntegerValueField(.keyboardEventKeycode), now: ProcessInfo.processInfo.systemUptime)
        switchHangul(pulse)
        let generation = longPressGeneration
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.longPressGeneration == generation else { return }
            if self.longPress.claimLong(now: ProcessInfo.processInfo.systemUptime) { self.performLongPress() }
        }
        longPressTimer = task
        DispatchQueue.main.asyncAfter(deadline: .now() + LongPressState.delay, execute: task)
        return true
    }
    func finishLongPress(code: Int64) {
        longPressTimer?.cancel(); longPressTimer = nil
        if longPress.release(key: code, now: ProcessInfo.processInfo.systemUptime).long { performLongPress() }
        longPressEvent = nil
        if pendingCapsState == nil { longPressOwner = nil }
    }
    func performLongPress() {
        guard engine.active, engine.longPressCapsLock, AXIsProcessTrusted(),
              longPressOwner == NSWorkspace.shared.frontmostApplication?.processIdentifier else { cancelLongPress(); return }
        beginCapsTransition(!longPressInitialCaps, pulse: longPressEvent.flatMap { nativeSwitchPulse(from: $0, marker: nativePulseMarker) },
            from: longPressSwitch)
    }
    // ESC takes the long-press path with a generated switch key. It has no owner app:
    // ESC often closes the window it was pressed in. `caps` is the lock ESC came with.
    func switchToLowercaseEnglish(caps: Bool) {
        // A transition already on its way ends lowercase; another pulse would switch back.
        // It is ESC's now, so it no longer depends on the app a long press started in.
        if pendingCapsState != nil { pendingCapsState = false; longPressOwner = nil; capsTransitionFeature = escapeSwitch; return }
        let language = currentLanguage
        guard escapeNeedsEnglish(language: language, upper: caps || rememberedUpper, switching: switchInFlight(from: language)) else { return }
        appSourceFocus.cancel()
        cancelLongPress()
        beginCapsTransition(false, pulse: nativeSwitchPulse(keyCode: engine.target.keyCode, marker: nativePulseMarker), from: escapeSwitch)
    }
    func switchFailure(_ feature: NSButton) -> String {
        feature === escapeSwitch ? "영어 전환을 확인하지 못했습니다. 영어와 한국어를 최근 입력 소스로 선택해주세요."
            : "영어 전환을 확인하지 못해 대문자 전환을 취소했습니다. 영어와 한국어를 최근 입력 소스로 선택해주세요."
    }
    func beginCapsTransition(_ desired: Bool, pulse: (CGEvent, CGEvent)?, from feature: NSButton) {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              availableSource("en") != nil else { cancelLongPress(); return }
        pendingCapsState = desired
        capsTransitionFeature = feature
        let from = language(current), switching = switchInFlight(from: from), route = englishRoute(from: from, switching: switching)
        if addedSourcesActive {
            // A switch on its way can land on any source, so English follows from there. Otherwise it goes straight to English.
            if switching { englishAfterLanding = true }
            else if from.hasPrefix("en") { completeCapsTransition(); return }
            else { guard let pulse, switchToEnglish(pulse) else { cancelLongPress(); return } }
        } else {
            switch route {
            case .now: completeCapsTransition(); return
            case .awaitSwitch: break
            case .sendSwitch:
                // Keep composition on the native shortcut path; no text replay or direct TIS selection.
                guard let pulse else { cancelLongPress(); return }
                postSwitchPulse(pulse)
                // Two are on their way back here, so neither is in flight from this source.
                if switching { sentSwitch = nil }
            }
        }
        // ESC switches only to reach English, so its own switch that went to another source goes back.
        let start = Self.sourceIdentity(current)?.id, revert = feature === escapeSwitch && route == .sendSwitch && !addedSourcesActive
        let generation = longPressGeneration
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.longPressGeneration == generation, self.pendingCapsState != nil else { return }
            let feature = self.capsTransitionFeature
            self.cancelLongPress()
            self.showSwitchError(self.switchFailure(feature), on: feature)
            if revert, let now = self.currentSource, !now.language.hasPrefix("en"), now.id != start,
               let pulse = nativeSwitchPulse(keyCode: self.engine.target.keyCode, marker: self.nativePulseMarker) {
                self.postSwitchPulse(pulse)
            }
        }
        capsConfirmationTimer = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: timeout)
    }
    func completeCapsTransition() {
        guard let desired = pendingCapsState else { return }
        guard engine.active, longPressOwner == nil || longPressOwner == NSWorkspace.shared.frontmostApplication?.processIdentifier else { cancelLongPress(); return }
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), language(current).hasPrefix("en") else {
            if englishAfterLanding, let current = currentSource, !switchInFlight(from: current.language) {
                englishAfterLanding = false
                if let pulse = nativeSwitchPulse(keyCode: engine.target.keyCode, marker: nativePulseMarker), switchToEnglish(pulse) { return }
            }
            return
        }
        englishAfterLanding = false
        pendingCapsState = nil
        capsConfirmationTimer?.cancel(); capsConfirmationTimer = nil
        do {
            try setCapsLock(desired)
            if capsPreservationActive { englishCaps.committedLongPress(desired) }
            scheduleCapsRestore()
            showSwitchError(nil, on: capsTransitionFeature)
        } catch { showSwitchError(error.localizedDescription, on: capsTransitionFeature) }
    }
    // Shown on the feature's checkbox until it next succeeds. Do not steal typing focus with a modal alert.
    func showSwitchError(_ message: String?, on feature: NSButton) {
        guard switchErrors[feature] != message else { return }
        switchErrors[feature] = message
        updatePressAccess()
    }
    func observeCaps(_ caps: Bool, capsKey: Bool = false) {
        guard caps != observedCaps else { return }
        let seen = observedCaps != nil
        observedCaps = caps
        // The Caps Lock key's own event has its path in the tap. After a reset a change is not known to be new.
        if seen && !capsKey && capsPreservationActive && !engine.sessionAway() {
            englishCaps.lockSeen(english: currentLanguage.hasPrefix("en"), actual: caps)
        }
        // After the event goes on; the option is read only on a change.
        if showsIconCase { DispatchQueue.main.async { [weak self] in self?.showIndicator() } }
    }
    // The tap does not see Caps Lock on another user's login window, and leaves it alone on the lock screen. Coming back
    // with English (or Korean showing the English case) selected, the lock as left there is the English case. A restore on
    // its way finishes first: unlocking can land in Korean while its input method turns the lock off.
    func followCapsLock() {
        guard capsPreservationActive, !englishCaps.switching, !engine.sessionAway() else { return }
        let source = currentSource
        englishCaps.capsKeyChanged(english: source?.language.hasPrefix("en") == true, actual: currentCaps, korean: showsEnglishCase(source))
    }
}
