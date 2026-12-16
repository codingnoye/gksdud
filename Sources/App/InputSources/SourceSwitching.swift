import AppKit
import Carbon

// The current input source, and the switches that reach another one with the keys typed meanwhile held.

extension AppDelegate {
    var currentLanguage: String {
        TISCopyCurrentKeyboardInputSource().map { language($0.takeRetainedValue()) } ?? ""
    }
    var currentSource: InputSourceIdentity? { TISCopyCurrentKeyboardInputSource().flatMap { Self.sourceIdentity($0.takeRetainedValue()) } }
    func language(_ source: TISInputSource) -> String {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else { return "" }
        return (Unmanaged<CFArray>.fromOpaque(pointer).takeUnretainedValue() as? [String])?.first ?? ""
    }
    func availableSource(_ prefix: String) -> TISInputSource? {
        let filter = [kTISPropertyInputSourceIsEnabled as String: true, kTISPropertyInputSourceIsSelectCapable as String: true, kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String] as CFDictionary
        let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] ?? []
        return list.first { language($0).hasPrefix(prefix) }
    }
    @objc func inputSourceChanged() {
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            guard let self else { return }
            let id = self.currentSource?.id
            self.telegramComposition.reset()
            if let id { self.sourceHistory.note(id) }
            self.observeSourceArrival(id)
            let added = self.addedSourcesActive
            guard self.sourceNotifications.handles(id, addedSources: added) else { return }
            // The switch on its way has landed, so the next ESC needs its own. With added sources the selections before a
            // switch notify too, while the source is still the one the switch leaves.
            if !added || self.sentSwitch.map({ self.currentLanguage != $0.from }) != false { self.sentSwitch = nil }
            guard !self.optionInput.busy else { return }
            self.completeCapsTransition()
            self.scheduleCapsRestore()
            self.restoreEnglishCaps()
            self.updateInputIndicator()
        }
    }
    // A source's key maps or goes back to the keyboard as its source comes and goes.
    @objc func enabledSourcesChanged() {
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            self?.sourceCache = nil; self?.nativeIconCache = [:]; self?.engine.nextFailure.clear(); self?.repair(); self?.addedSources.refresh(force: true)
        }
    }
    var addedSourcesActive: Bool { engine.active && !engine.paused && engine.addedSourcesEnabled && engine.accessibilityTrusted() }
    // The source a source's key's F-key goes to.
    func sourceKeyTarget(_ code: Int64) -> String? {
        guard targets.contains(where: { Int64($0.keyCode) == code }), addedSourcesActive,
              let key = engine.sourceKeyTargets.first(where: { Int64($0.value.keyCode) == code })?.key else { return nil }
        return engine.usedSourceKeys.first { $0.value == key }?.key
    }
    // The tap takes a source's key's F-key only while the key is mapped to it. When another mapping already sends that
    // F-key, the key is not applied and its presses stay that mapping's.
    func takesSourceKey(_ code: Int64) -> Bool {
        if sourceKeyGate.held.contains(code) { return true }
        guard targets.contains(where: { Int64($0.keyCode) == code }), addedSourcesActive,
              let target = engine.sourceKeyTargets.values.first(where: { Int64($0.keyCode) == code }) else { return false }
        return !engine.keyboards.result.blockedTargets.contains(target.usage)
    }
    // Sources' keys that are Space combinations. A Korean/English combination wins over them.
    var sourceCombos: [UInt64: String] { sourceCombos(besides: engine.chosenCombos) }
    func sourceCombos(besides chosen: [UInt64]) -> [UInt64: String] {
        guard addedSourcesActive else { return [:] }
        var combos: [UInt64: String] = [:]
        for (id, key) in engine.usedSourceKeys where spaceCombos.contains(key) && !chosen.contains(key) { combos[key] = id }
        return combos
    }
    // Keyboard input sources macOS offers now, in its order. Read again when macOS reports a change, not on every key.
    func enabledSources() -> [InputSourceIdentity] { loadSources().list }
    private func loadSources() -> (list: [InputSourceIdentity], layouts: Set<String>) {
        if let sourceCache { return sourceCache }
        let filter = [kTISPropertyInputSourceIsEnabled as String: true, kTISPropertyInputSourceIsSelectCapable as String: true,
                      kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String] as CFDictionary
        var list: [InputSourceIdentity] = [], layouts: Set<String> = []
        for source in TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] ?? [] {
            guard let identity = Self.sourceIdentity(source) else { continue }
            list.append(identity)
            if let type = TISGetInputSourceProperty(source, kTISPropertyInputSourceType),
               Unmanaged<CFString>.fromOpaque(type).takeUnretainedValue() as String == kTISTypeKeyboardLayout as String { layouts.insert(identity.id) }
        }
        sourceCache = (list, layouts)
        return (list, layouts)
    }
    func isLayout(_ id: String) -> Bool {
        let sources = loadSources()
        return sources.list.contains { $0.id == id } ? sources.layouts.contains(id) : Self.isLayout(id)
    }
    // Where switching is headed: a switch waiting for the one on its way, or that one until it lands.
    var logicalSource: InputSourceIdentity? {
        if let owner = sourceSwitchOwner, owner != frontmostPID() { return currentSource }
        if let target = queuedSwitch?.target { return target }
        if let id = switchLanding, let source = enabledSources().first(where: { $0.id == id }) { return source }
        return currentSource
    }
    // The saved cycle with the sources turned off still in their places; sources added since then are outside it.
    var cycleOrder: [String] { engine.cycleSources ?? defaultCycle(enabledSources()) }
    // The sources macOS offers, without the ones turned off here.
    func activeSources() -> [InputSourceIdentity] {
        let disabled = engine.disabledSources
        return enabledSources().filter { !disabled.contains($0.id) }
    }
    func hangulTarget(from current: InputSourceIdentity) -> InputSourceIdentity? {
        cycleTarget(current: current, cycle: cycleOrder, enabled: activeSources(), history: sourceHistory)
    }
    // The Korean/English key. Without added input sources, or a cycle of fewer than two, it sends the system shortcut alone.
    @discardableResult
    func switchHangul(_ pulse: (CGEvent, CGEvent)) -> Bool {
        retryStalledSwitch()
        // Typing on another machine with the sources in sync, the key goes on from the source both are in.
        let base = syncBase
        guard addedSourcesActive, let current = logicalSource, let target = hangulTarget(from: base ?? current) else {
            if let base, let target = syncToggleTarget(from: base) {
                syncAnnounce(target)
                // This Mac is there already when it missed the last switch.
                if currentSource?.id == target.id { return true }
            }
            postSwitchPulse(pulse); return true
        }
        syncAnnounce(target)
        return switchSource(to: target, from: current, pulse: pulse)
    }
    // A source's own key. False when there is nothing to switch with, so a Space goes back to the app; pressed in its source
    // with nowhere to go back to, it does nothing.
    func switchToKeySource(_ id: String, key: CGEvent) -> Bool {
        retryStalledSwitch()
        guard addedSourcesActive, let current = logicalSource,
              let pulse = nativeSwitchPulse(keyCode: engine.target.keyCode, marker: nativePulseMarker) else { return false }
        let enabled = activeSources()
        guard enabled.contains(where: { $0.id == id }) else { return false }
        // Typing on another machine, from the source both are in, as the Korean/English key does.
        guard let target = keySourceTarget(id, current: syncBase ?? current, returns: engine.sourceKeyReturns, enabled: enabled, history: sourceHistory) else { appSourceFocus.cancel(); return true }
        rememberCapsBeforeSwitch(key)
        syncAnnounce(target)
        _ = switchSource(to: target, from: current, pulse: pulse)
        return true
    }
    // The English a long press or ESC goes to: the most recent one in use, or any.
    func switchToEnglish(_ pulse: (CGEvent, CGEvent)) -> Bool {
        retryStalledSwitch()
        let inUse = activeSources().filter(isEnglish)
        guard let current = logicalSource,
              let english = sourceHistory.mostRecent(inUse.isEmpty ? enabledSources().filter(isEnglish) : inUse) else { return false }
        return switchSource(to: english, from: current, pulse: pulse)
    }
    static func isLayout(_ id: String) -> Bool {
        guard let source = sourceForID(id), let type = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return false }
        return Unmanaged<CFString>.fromOpaque(type).takeUnretainedValue() as String == kTISTypeKeyboardLayout as String
    }
    static func bundleID(_ id: String) -> String? {
        sourceForID(id).flatMap { TISGetInputSourceProperty($0, kTISPropertyBundleID) }.map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
    }
    func plannedSwitch(to target: InputSourceIdentity, from current: InputSourceIdentity) -> (plan: SwitchPlan, fresh: Bool) {
        var landed = sourceHistory; landed.note(current.id); landed.note(target.id)
        // A command can switch without added sources, when the Korean/English key goes between Korean and English.
        let next = addedSourcesActive ? cycleTarget(current: target, cycle: cycleOrder, enabled: activeSources(), history: landed)
            : languageToggleTarget(current: target, enabled: enabledSources(), history: landed)
        let previous = sourceHistory.validatedPrevious(of: current.id, system: readSystemSourceHistory())
        return (switchPlan(current: current, target: target, next: next?.id, previous: previous, isLayout: isLayout),
                previous == nil || previous != sourceHistory.previous(of: current.id))
    }
    // Only the system shortcut switches, as without added sources. Sources selected from here first only set where it goes.
    // Keep the last requested target separate from observed history. Wait before sending another pulse or changing the
    // native history under one already sent.
    // False when it could not: the target is gone or a selection failed. The shortcut is then not sent, as it would go
    // wherever the sources selected so far point.
    @discardableResult
    func switchSource(to target: InputSourceIdentity, from current: InputSourceIdentity, pulse: (CGEvent, CGEvent), owner expectedOwner: pid_t? = nil) -> Bool {
        let frontmost = frontmostPID()
        guard expectedOwner == nil || expectedOwner == frontmost else { return false }
        if let owner = sourceSwitchOwner, owner != frontmost { cancelSourceSwitch() }
        sourceSwitchOwner = frontmost
        if switchLanding == target.id { queuedSwitch = nil; return true }
        if switchLanding == nil && target.id == current.id { return true }
        if switchLanding != nil { queuedSwitch = (target, pulse); holdKeys = true; return true }
        let generation = landingGeneration, started = ProcessInfo.processInfo.systemUptime
        func canContinue() -> Bool {
            guard generation == landingGeneration else { return false }
            // TIS and its inter-selection wait can delay the event tap's mouse callback. Check clicks that happened
            // during setup too, before making another selection or posting a pulse into a window the user left.
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            let clicked = [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown].contains {
                CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) <= elapsed
            }
            guard frontmost == frontmostPID(), !clicked else { cancelSourceSwitch(discardKeys: clicked); return false }
            return true
        }
        // The input menu's next source is one shortcut away, as the previous one is: nothing is selected first. Not while
        // another switch is on its way: its notices would look like this one going elsewhere.
        if queuedSwitch == nil, let next = engine.liveNextTarget, engine.nextFailure.allows(next.name, at: ProcessInfo.processInfo.systemUptime),
           menuNext(after: current.id) == target.id, Self.sourceForID(target.id) != nil,
           let nextPulse = nativeSwitchPulse(keyCode: next.keyCode, marker: nativePulseMarker) {
            guard canContinue() else { return false }
            addedSources.showError(nil)
            postSwitchPulse(nextPulse)
            nextSent = (current.id, target.id, next.name)
            expectLanding(target, origin: current.id)
            return true
        }
        // The previous-source shortcut from here on. Its switcher, if gone, comes up while the sources are selected.
        wakeInputSwitcher(for: pulse, waiting: false)
        let setup = plannedSwitch(to: target, from: current), plan = setup.plan
        let bundles = ([current.id] + plan.selections + Array(sourceHistory.ids.prefix(2))).map(Self.bundleID)
        // A recently left third-party IME can retain stale state even when the history itself is known.
        let fresh = setup.fresh || involvesThirdParty(bundles)
        // Compatibility mode waits between any two selections.
        let gap: useconds_t = engine.addedSourcesCompatible ? 50_000 : 0
        var failed = Self.sourceForID(target.id) == nil
        if !plan.selections.isEmpty { sourceHistory.invalidatePrevious() }
        if fresh {
            guard canContinue() else { return false }
            failed = failed || !selectSourcesInHelpers(plan.selections, gap: gap, until: started + 0.8, canContinue: canContinue)
        } else {
            for (index, id) in plan.selections.enumerated() where !failed {
                if index > 0 && gap > 0 { usleep(gap) }
                guard canContinue() else { return false }
                guard let source = Self.sourceForID(id), TISSelectInputSource(source) == noErr else { failed = true; break }
            }
        }
        guard generation == landingGeneration else { return false }
        guard !failed else {
            // macOS's list may have changed without a notice yet.
            sourceCache = nil
            addedSources.showError("입력 소스를 전환하지 못했습니다.")
            updateInputIndicator()
            return false
        }
        // Waited for before the last look, so that a click or another app in the meantime still stops the pulse.
        wakeInputSwitcher(for: pulse, waiting: true)
        guard canContinue() else { return false }
        addedSources.showError(nil)
        // The frontmost app can see the selections before the shortcut's switch reaches it.
        if !plan.selections.isEmpty { sourceHistory.preparedPrevious(); holdKeys = true }
        postSwitchPulse(pulse)
        expectLanding(target, origin: plan.selections.last ?? current.id)
        return true
    }
    // A change notification does not identify who selected a source, so an unexpected arrival cannot teach this order.
    func menuNext(after id: String) -> String? {
        nextInMenu(menuOrder(enabledSources(), locale: Locale(identifier: Locale.preferredLanguages.first ?? "en")), after: id)
    }
    // A delayed retry or queued switch belongs to the app where it started, including switches requested by the CLI.
    func cancelSourceSwitch(discardKeys: Bool = false) {
        let discard = discardKeys || (sourceSwitchOwner != nil && sourceSwitchOwner != frontmostPID())
        if switchLanding != nil { sourceHistory.invalidatePrevious() }
        landingGeneration += 1
        queuedSwitch = nil; switchLanding = nil; sourceArrival = nil; nextSent = nil; sourceSwitchOwner = nil
        sentSwitch = nil
        // Keys captured in the old input window must not be replayed into the newly focused app.
        if discard { discardHeldKeys() }
        else { releaseHeldKeys() }
    }
    // A key pressed while a switch that changed nothing is still awaited is the user trying again, not asking to go on
    // from where that switch was headed: it would wait behind it and be dropped with it. So the awaited one is given up,
    // and the key starts from the source in use, by selections, as the shortcut alone went unheard. Only when the app
    // with keyboard focus answers: one that is busy still has the first shortcut to go through, and a second would undo it.
    func retryStalledSwitch(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard switchLanding != nil, sourceSwitchOwner == frontmostPID(), sourceArrival?.stalled(at: now) == true,
              keyFocusAnswers() else { return }
        if let sent = nextSent { engine.nextFailure.failed(sent.key, at: now, attempt: landingGeneration) }
        cancelSourceSwitch()
    }
    func sourceMouseDown() {
        guard switchLanding != nil || holdKeys else { return }
        cancelSourceSwitch(discardKeys: true)
    }
    func observeSourceArrival(_ id: String?) {
        guard switchLanding != nil else { return }
        sourceArrival?.observe(id, at: ProcessInfo.processInfo.systemUptime)
        let generation = landingGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + SourceArrival.settling) { [weak self] in
            guard let self, self.landingGeneration == generation else { return }
            self.settleSourceArrival(self.currentSource?.id, at: ProcessInfo.processInfo.systemUptime)
        }
    }
    func settleSourceArrival(_ id: String?, at now: TimeInterval) {
        guard switchLanding != nil, let arrival = sourceArrival else { return }
        guard sourceSwitchOwner == frontmostPID() else { cancelSourceSwitch(); return }
        switch arrival.outcome(id, at: now) {
        case .waiting: return
        case .arrived:
            if nextSent != nil { engine.nextFailure.clear() }
            nextSent = nil; switchLanding = nil; sourceArrival = nil
            updateInputIndicator()
            runQueuedSwitch()
        case .interrupted:
            // An external selection and a misdirected pulse look identical. Never force the old target back or run its
            // queued request: the next explicit key starts from the actual source and rebuilds uncertain history.
            // Having reached its target, the next-source shortcut worked: what came after was chosen elsewhere.
            if let sent = nextSent {
                if arrival.sawTarget { engine.nextFailure.clear() }
                else { engine.nextFailure.failed(sent.key, at: now, attempt: landingGeneration) }
            }
            cancelSourceSwitch()
            updateInputIndicator()
        }
    }
    // Until the switch lands the icon keeps showing where it started, not the sources selected on the way. Timeouts
    // cancel only: another app may have selected even the original source without an identifiable notification.
    func expectLanding(_ target: InputSourceIdentity, origin: String) {
        switchLanding = target.id
        sourceArrival = SourceArrival(target: target.id, origin: origin, started: ProcessInfo.processInfo.systemUptime)
        landingGeneration += 1
        let generation = landingGeneration
        let owner = sourceSwitchOwner
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.landingGeneration == generation else { return }
            guard owner == frontmostPID() else { self.cancelSourceSwitch(); return }
            guard self.switchLanding != nil else { return }
            self.sourceHistory.invalidatePrevious()
            if let sent = self.nextSent { self.engine.nextFailure.failed(sent.key, at: ProcessInfo.processInfo.systemUptime, attempt: generation) }
            // The front app may just be busy. Do not reorder its sources and send a second pulse while the first is queued.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.expireSourceSwitch(generation: generation, owner: owner)
            }
        }
    }
    func expireSourceSwitch(generation: Int, owner: pid_t?) {
        guard landingGeneration == generation, switchLanding != nil else { return }
        guard owner == frontmostPID() else { cancelSourceSwitch(discardKeys: true); return }
        // With the input window unchanged, a timeout releases its text in the current source instead of losing it.
        cancelSourceSwitch()
        updateInputIndicator()
    }
    // The switch that waited for the last one to land; once none is on its way, the keys held meanwhile go on. macOS
    // reports the switch a moment before the frontmost app's input method is ready, so they wait a little longer.
    func runQueuedSwitch() {
        guard sourceSwitchOwner == frontmostPID() else { cancelSourceSwitch(); return }
        if let queued = queuedSwitch {
            queuedSwitch = nil
            if let current = currentSource { switchSource(to: queued.target, from: current, pulse: queued.pulse) }
        }
        guard switchLanding == nil, holdKeys else { return }
        releaseHeldKeys()
    }
    // Bounded: past it the keys go on in whatever source is current.
    @discardableResult
    func holdKey(_ event: CGEvent) -> Bool {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        // A key already delivered before buffering started still needs its release, even if the buffer is cancelled.
        if event.type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0 && !bufferedSourceKeys.contains(code) { return false }
        if event.type == .keyUp && !bufferedSourceKeys.contains(code) { return false }
        guard let copy = event.copy() else { return false }
        if event.type == .keyDown { bufferedSourceKeys.insert(code) }
        else if event.type == .keyUp { bufferedSourceKeys.remove(code) }
        heldKeys.append(copy)
        if heldKeys.count >= 128 { releaseHeldKeys() }
        return true
    }
    func discardHeldKeys() {
        sourceDiscardedKeys.discard(heldKeys)
        heldKeys.removeAll(); bufferedSourceKeys.removeAll(); holdKeys = false
    }
    // In order, marked so the tap lets them through.
    func releaseHeldKeys() {
        if let owner = sourceSwitchOwner, owner != frontmostPID() { discardHeldKeys(); return }
        holdKeys = false
        let keys = heldKeys
        heldKeys = []; bufferedSourceKeys.removeAll()
        let caps = currentCaps
        for key in keys {
            // With the lock as it is now, as a key pressed now would have it.
            key.flags = capsFlags(key.flags, caps: caps)
            swapBackquote(key)
            key.setIntegerValueField(.eventSourceUserData, value: nativePulseMarker); postHeldKey(key)
        }
    }
    // Read independently of change notifications: several changes may precede even the first callback.
    func readSystemSourceHistory() -> [String] {
        let domain = "com.apple.HIToolbox" as CFString
        CFPreferencesAppSynchronize(domain)
        let entries = CFPreferencesCopyAppValue("AppleInputSourceHistory" as CFString, domain) as? [[String: Any]] ?? []
        let filter = [kTISPropertyInputSourceIsEnabled as String: true, kTISPropertyInputSourceIsSelectCapable as String: true,
                      kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String] as CFDictionary
        let infos = (TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] ?? []).compactMap { source -> SourceInfo? in
            func text(_ key: CFString) -> String? { TISGetInputSourceProperty(source, key).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } }
            guard let id = text(kTISPropertyInputSourceID) else { return nil }
            return SourceInfo(id: id, mode: text(kTISPropertyInputModeID), bundle: text(kTISPropertyBundleID),
                              layout: text(kTISPropertyInputSourceType) == kTISTypeKeyboardLayout as String)
        }
        return systemHistory(entries, sources: infos)
    }
    // The recent sources macOS keeps, as far as they are known; otherwise only the current one.
    func seedSourceHistory() {
        let ids = readSystemSourceHistory(), current = currentSource?.id
        sourceHistory = SourceHistory(ids.first == current ? ids : current.map { [$0] } ?? [])
    }
    // Korean and English show this app's icons, other sources their own, or a badge without one.
    func sourceIcon(_ source: InputSourceIdentity) -> NSImage {
        isKorean(source) || isEnglish(source) ? sourceMenuIcon(korean: isKorean(source), upper: englishCase())
            : cachedNativeIcon(source.id) ?? badgeImage(label: sourceBadgeLabel(source.language, position: sourcePosition(source.id)), filled: false)
    }
    func cachedNativeIcon(_ id: String) -> NSImage? {
        if let cached = nativeIconCache[id] { return cached }
        let image = nativeSourceIcon(id)
        nativeIconCache[id] = .some(image)
        return image
    }
    // Each source's own icon, as macOS gives it; Korean's and English's often have no file.
    func nativeSourceIcon(_ id: String) -> NSImage? {
        let list = TISCreateInputSourceList([kTISPropertyInputSourceID as String: id] as CFDictionary, true)?.takeRetainedValue() as? [TISInputSource]
        guard let source = list?.first, let pointer = TISGetInputSourceProperty(source, kTISPropertyIconImageURL) else { return nil }
        let url = Unmanaged<CFURL>.fromOpaque(pointer).takeUnretainedValue() as URL
        var image = NSImage(contentsOf: url)
        // An asset catalog may hold the image even when its file URL does not exist.
        if image == nil, let bundleID = Self.bundleID(id),
           let bundle = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).flatMap(Bundle.init(url:)) {
            image = bundle.image(forResource: url.deletingPathExtension().lastPathComponent) ?? bundle.image(forResource: url.lastPathComponent)
        }
        // A copy, as the bundle's image is shared; resized keeping its shape.
        guard let image = image?.copy() as? NSImage, image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(22 / image.size.width, 20 / image.size.height)
        image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        // Black glyphs like Apple's are drawn in the text color, as the input menu does, so they show in dark mode too.
        if !image.isTemplate { image.isTemplate = Self.colorless(image) }
        return image
    }
    static func colorless(_ image: NSImage) -> Bool {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 22, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: 22, height: 20))
        NSGraphicsContext.restoreGraphicsState()
        for x in 0..<22 { for y in 0..<20 {
            guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.1 else { continue }
            let channels = [color.redComponent, color.greenComponent, color.blueComponent]
            if channels.max()! - channels.min()! > 0.08 || channels.max()! > 0.35 { return false }
        } }
        return true
    }
    // Counted in the cycle's order, which starts as Korean, English, then the rest; a source outside it follows that
    // default order.
    func sourcePosition(_ id: String) -> Int? {
        if let index = cycleOrder.firstIndex(of: id) { return index + 1 }
        return defaultCycle(enabledSources()).firstIndex(of: id).map { $0 + 1 }
    }
    // An input method's modes are named after it, as other input methods can name theirs the same.
    static func sourceTitle(_ id: String) -> String {
        let list = TISCreateInputSourceList([kTISPropertyInputSourceID as String: id] as CFDictionary, true)?.takeRetainedValue() as? [TISInputSource]
        guard let source = list?.first else { return id }
        func text(_ key: CFString) -> String? {
            TISGetInputSourceProperty(source, key).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
        }
        let name = text(kTISPropertyLocalizedName) ?? id
        guard let bundleID = text(kTISPropertyBundleID), !bundleID.hasPrefix("com.apple.") else { return name }
        let bundle = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).flatMap(Bundle.init(url:))
        let provider = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
        return sourceDisplayTitle(name, provider: provider)
    }
    // The settings' order: the cycle, then the other sources in use, then the ones turned off, each as macOS lists them
    // but the cycle. Saved sources macOS no longer offers are left out until they come back.
    func sourceGroups() -> (cycle: [InputSourceIdentity], other: [InputSourceIdentity], off: [InputSourceIdentity]) {
        let enabled = enabledSources(), active = activeSources(), order = cycleOrder
        let cycle = order.compactMap { id in active.first { $0.id == id } }
        let other = active.filter { source in !cycle.contains(source) }
        let off = enabled.filter { source in !active.contains(source) }
        return (cycle, other, off)
    }
    // The 한국어 and 영어 menu items: with added sources, the first source of that language in use.
    func menuLanguageSource(_ prefix: String) -> InputSourceIdentity? {
        let candidates = engine.addedSourcesEnabled ? activeSources() : []
        return candidates.first { $0.language.hasPrefix(prefix) } ?? enabledSources().first { $0.language.hasPrefix(prefix) }
    }
    // The menu lists the other sources in use after Korean and English, in the settings' order.
    var menuSources: [InputSourceIdentity] {
        guard engine.addedSourcesEnabled else { return [] }
        let groups = sourceGroups(), shown = [menuLanguageSource("ko")?.id, menuLanguageSource("en")?.id]
        return (groups.cycle + groups.other).filter { !shown.contains($0.id) }
    }
    func refreshAddedMenuItems(_ menu: NSMenu) {
        for entry in menu.items where entry.action == #selector(selectAddedSource(_:)) { menu.removeItem(entry) }
        guard let english = menu.items.firstIndex(where: { $0.action == #selector(selectEnglish) }) else { return }
        for (offset, source) in menuSources.enumerated() {
            let entry = NSMenuItem(title: Self.sourceTitle(source.id), action: #selector(selectAddedSource(_:)), keyEquivalent: "")
            entry.target = self; entry.representedObject = source.id; entry.image = sourceIcon(source)
            menu.insertItem(entry, at: english + 1 + offset)
        }
    }
    @objc func selectAddedSource(_ sender: NSMenuItem) {
        appSourceFocus.cancel(); cancelSourceSwitch(discardKeys: true)
        if let id = sender.representedObject as? String, let source = Self.sourceForID(id) {
            rememberCapsBeforeSwitch()
            if let chosen = enabledSources().first(where: { $0.id == id }) { syncAnnounce(chosen) }
            _ = TISSelectInputSource(source)
        }
        updateInputIndicator()
    }
    func addedSourcesChanged() {
        cancelLongPress(); sourceCache = nil; engine.nextFailure.clear(); seedSourceHistory(); engine.refreshSystemFKeys()
        ensureKeyTap(); repair()
        do { try engine.updateNextShortcut() } catch { addedSources.showError(error.localizedDescription) }
        releaseKoreanCapsLock()
        addedSources.refresh(force: true)
        updateInputIndicator()
    }
    // A Korean/English key can also be a source's key; it stays a Korean/English key once confirmed. False keeps the old keys.
    func confirmSourceKeys(_ keys: [UInt64]? = nil) -> Bool {
        guard let (id, key) = engine.sourceKeysAmongHangulKeys(keys).min(by: { $0.value < $1.value }) else { return true }
        let alert = NSAlert(); alert.messageText = "\(sourceName(key))은 \(Self.sourceTitle(id))의 전용 전환 키입니다."
        alert.informativeText = "한영 키로 바꾸면 전용 전환 키가 해제됩니다."
        alert.addButton(withTitle: "변경"); alert.addButton(withTitle: "취소")
        return runAlert(alert) == .alertFirstButtonReturn
    }
    // Only once the key is saved as a Korean/English key, so a later warning that cancels the change keeps it. Saved keys of
    // sources that are gone go too, so they do not come back as Korean/English keys.
    func releaseSourceKeys() {
        let taken = engine.sourceKeys.filter { engine.defaultSources.contains($0.value) || engine.keyboards.maps($0.value, default: engine.defaultSources) }
        guard !taken.isEmpty else { return }
        for id in taken.keys { engine.setSourceKey(nil, for: id) }
        addedSources.refresh(force: true)
    }
}
