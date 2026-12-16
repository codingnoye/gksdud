import AppKit
import Carbon
import ServiceManagement

// Read from the session: secure input turns on and off on the lock screen, and the lock notice can come 0.5 seconds late.
func screenLockedOrAway() -> Bool {
    guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return info["CGSSessionScreenIsLocked"] as? Bool == true || info[kCGSessionOnConsoleKey as String] as? Bool == false
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, NSTextFieldDelegate {
    let engine: Engine
    init(engine: Engine = Engine()) { self.engine = engine; super.init() }
    let installer = UpdateInstaller()
    var preparedToRelaunch = false
    lazy var optionInput = makeOptionInput()
    lazy var updates = UpdateChecker(defaults: engine.defaults)
    var updateTimer: Timer?
    var tabButtons: [NSButton] = []
    var tabPanels: [NSStackView] = []
    var selectedTab = 0
    let updateHeading = NSTextField(wrappingLabelWithString: "")
    let updateSummary = NSTextView()
    let updateScroll = NSScrollView()
    let updateStatus = NSTextField(wrappingLabelWithString: "")
    let updateButton = NSButton(title: "업데이트 설치", target: nil, action: nil)
    let checkUpdateButton = NSButton(title: "업데이트 확인", target: nil, action: nil)
    let channelPicker = NSPopUpButton()
    var specialButtons: [NSButton] = []
    let specialStatus = NSTextField(wrappingLabelWithString: "")
    var item: NSStatusItem?
    var window: NSWindow!
    var keyboardSettings: KeyboardSettingsController?
    let keyboardWarning = NSTextField(wrappingLabelWithString: "")
    let keyboardWarningRow = NSStackView()
    let warningBadge = WarningBadgeView()
    let picker = SourcePicker()
    let targetPicker = NSPopUpButton()
    let testInput = NSTextField()
    let inputBadge = NSImageView()
    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field === testInput else { return }
        // Save only our test field, without modifying the editor or its marked text.
        engine.testInputText = field.stringValue
    }
    let iconPicker = NSPopUpButton()
    let koreanPreview = NSImageView()
    let englishPreview = NSImageView()
    var iconStyle: Int { let value = engine.defaults.integer(forKey: "iconStyle"); return (0...3).contains(value) ? value : 0 }
    // The case option waits while the menu bar icon is hidden, as replacing the Mac input menu does.
    var showsIconCase: Bool { engine.defaults.bool(forKey: "iconCase") && !engine.defaults.bool(forKey: "hidden") }
    let enabled = NSButton(checkboxWithTitle: "활성화", target: nil, action: nil)
    let login = NSButton(checkboxWithTitle: "로그인 시 시작", target: nil, action: nil)
    let showInMenuBar = NSButton(checkboxWithTitle: "메뉴바에 표시", target: nil, action: nil)
    let replaceInputMenu = NSButton(checkboxWithTitle: "Mac 입력기 아이콘 대체", target: nil, action: nil)
    let iconCaseSwitch = NSButton(checkboxWithTitle: "대소문자를 영문 아이콘에 반영", target: nil, action: nil)
    let updateBadgeSwitch = NSButton(checkboxWithTitle: "업데이트 가능 표시", target: nil, action: nil)
    // Whether the menu bar icon shows the update arrow.
    var updateArrow = false
    var showsUpdateBadge: Bool { engine.defaults.object(forKey: "updateBadge") as? Bool ?? true }
    let status = NSTextField(wrappingLabelWithString: "")
    var timer: Timer?
    var menuInputTimer: Timer?
    var observers: [NSObjectProtocol] = []
    var keyTap: CFMachPort?
    var keyTapSource: CFRunLoopSource?
    var pressGate = PressGate()
    var spaceGate = SpaceComboGate()
    // The F-keys of the sources' keys.
    var sourceKeyGate = PressGate()
    var nativeRemote = NativeRemoteGate()
    var sourceHistory = SourceHistory()
    var landingGeneration = 0
    var sourceSwitchOwner: pid_t?
    var frontmostPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var appSourceFocus = AppSourceFocus()
    lazy var appSourcesSettings = AppSourcesSettings(owner: self)
    lazy var labSettings = LabSettings(owner: self)
    lazy var sync = Sync(owner: self)
    lazy var syncSettings = SyncSettings(owner: self)
    lazy var remoteAppsSettings = RemoteAppsSettings(owner: self)
    var remoteSenders = RemoteSenders()
    var loneCommand = LoneCommandGate()
    // The last key or click came from another machine's keyboard or pointer.
    var remoteControlled = false
    var frontBundleID: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    // The apps a command names, and what each one found is called until the command lists it.
    var findApp: (String) -> RemoteApp? = RemoteApps.find
    var foundAppNames: [String: String] = [:]
    lazy var remoteFront: () -> Bool = { [unowned self] in self.frontBundleID().map(self.remoteApps.contains) ?? false }
    // A scroll or drag this recently, which the tap does not see.
    var remotePointerMoved: (TimeInterval) -> Bool = { elapsed in
        [CGEventType.scrollWheel, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged].contains {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) <= elapsed
        }
    }
    // Whether the app with keyboard focus answers at once. One that does has gone through the events sent to it a while ago.
    var keyFocusAnswers: () -> Bool = {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        let app = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(app, 0.05)
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &role) == .success
    }
    // The source a switch is on its way to, and one that waits for it to land.
    var switchLanding: String?
    var sourceArrival: SourceArrival?
    var queuedSwitch: (target: InputSourceIdentity, pulse: (CGEvent, CGEvent))?
    // The next-source shortcut on its way. Unexpected arrivals cannot be attributed to this shortcut.
    var nextSent: (from: String, target: String, key: String)?
    // Keys typed while such a switch is on its way.
    var holdKeys = false
    var heldKeys: [CGEvent] = []
    var bufferedSourceKeys: Set<Int64> = []
    var sourceDiscardedKeys = SourceDiscardedKeys()
    var postHeldKey: (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }
    var inputSwitcher = InputSwitcher()
    var sourceCache: (list: [InputSourceIdentity], layouts: Set<String>)?
    // With added sources, selections that end where they started notify too; they change nothing to restore.
    var sourceNotifications = SourceNotifications()
    // A switch on its way when ESC or a hold wanted English; with added sources it can land elsewhere.
    var englishAfterLanding = false
    lazy var addedSources = AddedSourcesSettings(owner: self)
    var longPress = LongPressState()
    var longPressTimer: DispatchWorkItem?
    var longPressEvent: CGEvent?
    var longPressOwner: pid_t?
    var longPressInitialCaps = false
    var longPressGeneration = 0
    var pendingCapsState: Bool?
    lazy var capsTransitionFeature = longPressSwitch
    var switchErrors: [NSButton: String] = [:]
    var sentSwitch: SentSwitch?
    // Tests answer warnings here without a modal loop.
    var runAlert: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    var capsConfirmationTimer: DispatchWorkItem?
    var englishCaps = EnglishCapsState()
    var telegramComposition = TelegramEnter()
    var remoteKeyboards = RemoteKeyboards()
    // When the tap last saw the Korean/English key go down; a long press it never saw went to another Mac.
    var tapTargetDown: TimeInterval?
    lazy var remoteHold = RemoteHoldMonitor(target: { [unowned self] in self.engine.target.usage }, tapDown: { [unowned self] in self.tapTargetDown })
    var capsRestoreGeneration = 0
    var capsRestoreTasks: [DispatchWorkItem] = []
    let nativePulseMarker = Int64.random(in: 1...Int64.max)
    let pressAccess = NSButton(title: "접근성 권한 허용", target: nil, action: nil)
    let pressAccessRequired = NSTextField(labelWithString: "필수")
    let advancedButton = NSButton(title: "고급 설정", target: nil, action: nil)
    // Titles and hints of the settings tabs, with their colors, dimmed along with the controls.
    var settingLabels: [(label: NSTextField, color: NSColor)] = []
    let longPressSwitch = NSButton(checkboxWithTitle: "길게 눌러 대소문자 전환", target: nil, action: nil)
    let preserveCapsSwitch = NSButton(checkboxWithTitle: "한영 전환시 대소문자 보존", target: nil, action: nil)
    let koreanCapsSwitch = NSButton(checkboxWithTitle: "한글 상태에서도 Caps Lock으로 대소문자 전환", target: nil, action: nil)
    let escapeSwitch = NSButton(checkboxWithTitle: "ESC 누를 시 영소문자로 변경", target: nil, action: nil)
    let backquoteSwitch = NSButton(checkboxWithTitle: "한글 상태에서 ₩와 ` 반전", target: nil, action: nil)
    let universalControlSwitch = NSButton(checkboxWithTitle: "유니버설 컨트롤 호환 모드", target: nil, action: nil)
    let remoteCommandSwitch = NSButton(checkboxWithTitle: "Parsec ⌘ 호환 모드", target: nil, action: nil)
    var backquote = BackquoteSwap()
    let installCLI = NSButton(title: "CLI 설치", target: nil, action: nil)
    var commandPort: CFMessagePort?
    var commandSession: CommandSession?
    // Tests take a command's errors here instead of a window.
    var presentCommandErrors: (([String]) -> Void)?
    var returningFromPermissionSettings = false
    let permissionGuide = PermissionGuide()
    // The permission of the self-signed build was removed: ask for it again, on every launch until it is given, and then turn
    // back on the activation that turning off without it undid. Kept until then, as the app can quit first.
    var askForPermission = false
    var reactivateWhenTrusted: Bool {
        get { engine.defaults.bool(forKey: "permissions.reactivate") }
        set { engine.defaults.set(newValue, forKey: "permissions.reactivate") }
    }
    // A launch asking again finds the activation undone already, and keeps what the first one saved.
    func keepActivationUntilTrusted() { if engine.active { reactivateWhenTrusted = true } }
    var permissionSettingsWasActive = false
    func finishPermissionVisit() {
        guard returningFromPermissionSettings else { return }
        returningFromPermissionSettings = false
        permissionSettingsWasActive = false
        ensureKeyTap()
        showSettings()
    }
    func windowWillClose(_ notification: Notification) {
        // Respect an explicit close of our settings window.
        returningFromPermissionSettings = false
        permissionSettingsWasActive = false
    }
    // The lock as the tap last saw it on a key, nil while no tap watches it.
    var observedCaps: Bool?
    func permissionAgainAlert() -> NSAlert {
        let name = BuildKind.appName, alert = NSAlert()
        alert.messageText = "손쉬운 사용 권한을 다시 허용해주세요"
        alert.informativeText = "\(name)가 Apple 서명 버전으로 바뀌어, 이전에 허용한 권한을 macOS가 더 이상 인정하지 않습니다. 다음 창에서 시스템 설정을 열고 \(name)를 켜주세요. 켜면 한영 전환도 다시 켜집니다."
        alert.addButton(withTitle: "계속")
        return alert
    }
    @objc func requestPressAccess() {
        returningFromPermissionSettings = true
        permissionSettingsWasActive = false
        UpdateValidation.forgetUnusablePermissions(defaults: engine.defaults)
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        // Let the system prompt offer Settings; do not open it before the user chooses.
        _ = AXIsProcessTrustedWithOptions(options)
        permissionGuide.start()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let mainMenu = NSMenu()
        let appEntry = NSMenuItem(); let appMenu = NSMenu(title: BuildKind.current.displayName)
        appMenu.addItem(withTitle: "\(BuildKind.current.displayName) 종료", action: #selector(quit), keyEquivalent: "q").target = self
        appEntry.submenu = appMenu; mainMenu.addItem(appEntry)
        let editEntry = NSMenuItem(); let editMenu = NSMenu(title: "편집")
        for (title, action, key) in [("잘라내기", "cut:", "x"), ("복사", "copy:", "c"), ("붙여넣기", "paste:", "v"), ("모두 선택", "selectAll:", "a")] {
            editMenu.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        editEntry.submenu = editMenu; mainMenu.addItem(editEntry)
        NSApp.mainMenu = mainMenu
        if askForPermission { keepActivationUntilTrusted() }
        seedSourceHistory(); engine.migrateAddedSources(enabled: enabledSources(), history: sourceHistory)
        engine.availableSources = { [weak self] in self.map { Set($0.enabledSources().map(\.id)) } }
        buildWindow()
        updateMenu()
        updates.onChange = { [weak self] in self?.refreshUpdates() }
        installer.onChange = { [weak self] in self?.refreshUpdates() }
        installer.onReady = { [weak self] prepared in self?.installPreparedUpdate(prepared) }
        updates.check()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in self?.updates.check() }
        updateTimer?.tolerance = 60
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(inputSourceChanged), name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(enabledSourcesChanged), name: Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String), object: nil)
        engine.sessionAway = screenLockedOrAway
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(screenLockChanged), name: Notification.Name(name), object: nil)
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] notice in
            guard let self, let owner = self.longPressOwner,
                  let app = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if owner != app.processIdentifier { self.cancelLongPress() }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] notice in
            guard let self, self.returningFromPermissionSettings,
                  let app = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if app.bundleIdentifier == "com.apple.systempreferences" {
                self.permissionSettingsWasActive = true
            } else if self.permissionSettingsWasActive {
                // Defer until the destination application has finished activating.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.finishPermissionVisit() }
            }
        })
        appSourceFocus.begin(frontmostPID())
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] notice in
            self?.optionInput.cancel(focusChanged: true)
            self?.telegramComposition.reset()
            self?.updateRemoteHold()
            if let self, let owner = self.sourceSwitchOwner, owner != self.frontmostPID() { self.cancelSourceSwitch() }
            if let app = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { self?.appSourceActivated(app); self?.remoteAppActivated(app) }
        })
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            // Keys held for a switch must not go on under the lock screen or after waking.
            self?.appSourceFocus.cancel(); self?.cancelSourceSwitch(discardKeys: true); self?.optionInput.cancel()
        })
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.recover() })
        }
        // Low-cost service enumeration also covers Bluetooth/USB reconnects and delayed wake.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.repair() }
        timer?.tolerance = 0.2
        do { try engine.resume() } catch { report(error) }
        seedSourceHistory(); engine.refreshSystemFKeys(); turnOffUnusedKoreanCaps()
        repair()
        // Once launching has applied the settings, so a command right after `gksdud start` finds it ready.
        startCommandServer()
        // Restarted by an update, the window comes back on the tab it was installed from. Asking for the permission again opens it
        // on the way back from System Settings instead, as a window shown first would cover the system's request.
        if !askForPermission {
            if ProcessInfo.processInfo.environment["GKSDUD_UPDATE_READY"] != nil { showAbout() }
            else if showInMenuBar.state == .off || CommandLine.arguments.contains("--settings") { showSettings() }
        }
        // Why it asks again, then the system's request, which offers its settings; coming back from there opens this app's.
        if askForPermission {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                NSApp.activate(ignoringOtherApps: true); _ = self.runAlert(self.permissionAgainAlert())
                self.requestPressAccess()
            }
        }
        UpdateInstaller.acknowledgeLaunch()
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        guard window != nil else { return }
        ensureKeyTap()
        if returningFromPermissionSettings && permissionSettingsWasActive { finishPermissionVisit() }
    }
    // Icons are kept, so the refresh every second finds the one showing and sets nothing.
    var iconCache: [String: NSImage] = [:]
    // The menu bar icon with the update arrow: a circle in the icon's own color at its bottom right, apart from it, with the
    // arrow cut out of it.
    var arrowIcon: (base: NSImage, image: NSImage)?
    // Input sources' own icons by ID, nil for one without; read again when macOS's sources change.
    var nativeIconCache: [String: NSImage?] = [:]
    // The current source as last read, and its badge text when it is neither Korean nor English.
    var indicator: (source: InputSourceIdentity, badge: String)?
    func menuWillOpen(_ menu: NSMenu) {
        refreshAddedMenuItems(menu)
        updateInputIndicator()
        // Menu tracking can delay input-source notifications. Keep the open menu
        // and settings badge current without running hardware repair in this mode.
        menuInputTimer?.invalidate()
        let refresh = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.updateInputIndicator()
        }
        menuInputTimer = refresh
        RunLoop.main.add(refresh, forMode: .eventTracking)
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        for entry in menu.items {
            switch entry.action {
            case #selector(menuEnabled): entry.state = engine.active && !engine.paused ? .on : .off; entry.isEnabled = engine.accessibilityTrusted()
            case #selector(menuLogin): entry.state = login.state; entry.isEnabled = engine.accessibilityTrusted()
            case #selector(menuHidden): entry.state = showInMenuBar.state; entry.isEnabled = engine.accessibilityTrusted()
            case #selector(selectKorean): entry.isEnabled = menuLanguageSource("ko") != nil
            case #selector(selectEnglish): entry.isEnabled = menuLanguageSource("en") != nil
            default: break
            }
        }
        menu.autoenablesItems = false
    }
    func menuDidClose(_ menu: NSMenu) {
        menuInputTimer?.invalidate()
        menuInputTimer = nil
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { if showInMenuBar.state == .off { showSettings() }; return true }
    func applyNow() {
        guard !engine.isUpdatingSettings else { return }
        defer { resetSelection(); refreshKeyboardState() }
        let keys = picker.selection ?? engine.defaultSources
        let target = switchTargets[targetPicker.indexOfSelectedItem]
        guard confirmMapping(keys, target: target) else { resetSelection(); return }
        do { _ = try engine.apply(sources: keys, target: target); lastError = ""; stickyError = ""; repairFailed = false; ensureKeyTap(); refreshStatus() } catch { report(error); resetSelection() }
    }
    func restoreNow() {
        optionInput.cancel()
        guard !engine.isUpdatingSettings else { return }
        cancelLongPress()
        do { try engine.restore(); lastError = ""; stickyError = ""; repairFailed = false; refreshStatus() } catch { report(error) }
        resetSelection(); syncCapsPreservation(); updatePressAccess(); refreshKeyboardState()
    }
    func recover() { appSourceFocus.cancel(); cancelSourceSwitch(); sourceCache = nil; engine.nextFailure.clear(); engine.followedNext = nil; observedCaps = nil; optionInput.cancel(); if capsRestoreTasks.isEmpty { englishCaps.switching = false }; cancelLongPress(); longPress = LongPressState(); telegramComposition.reset(); pressGate.held.removeAll(); nativeRemote = NativeRemoteGate(); spaceGate = SpaceComboGate(); sourceKeyGate.held.removeAll(); for delay in [0.5, 2.0, 5.0] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.repair() } } }
    // The 1-second repair follows the lock too; this only makes it sooner.
    @objc func screenLockChanged(_ notification: Notification) {
        // Keys held for a switch are dropped when locking: released now, they would go into the password field.
        appSourceFocus.cancel(); cancelSourceSwitch(discardKeys: notification.name.rawValue == "com.apple.screenIsLocked")
        // Key releases on the lock screen never reached the tap, so keys held before it count as released.
        if notification.name.rawValue == "com.apple.screenIsUnlocked" { recover() }
        repair()
    }
    func repair() {
        guard !engine.isUpdatingSettings else { return }
        // Without Accessibility there is no tap to switch with, so activation turns off and stays off until turned on again.
        if engine.active && !engine.accessibilityTrusted() { restoreNow(); return }
        if reactivateWhenTrusted && engine.accessibilityTrusted() { reactivateWhenTrusted = false; enabled.state = .on; toggleEnabled() }
        ensureKeyTap()
        sync.update()
        if engine.active && !engine.paused && !engine.sessionAway() { inputSwitcher.wake(waiting: false) }
        do { try engine.repair(); if repairFailed { repairFailed = false; stickyError = "" } } catch { report(error); repairFailed = !(error is KeyboardError) }
        // This follows the session itself, as the unlock notice can come late. Not at once: right after unlocking, the lock
        // screen's U.S. can still be selected.
        let away = engine.sessionAway()
        if sessionWasAway && !away { observedCaps = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.followCapsLock() } }
        sessionWasAway = away
        if engine.keyboards.result.pending == 0 { lastError = "" }
        refreshStatus(); refreshKeyboardState()
    }
    // Only conditions the user must act on; each stays until it is resolved.
    func refreshStatus() {
        let result = engine.keyboards.result
        status.stringValue = result.pending > 0 ? "키보드 설정을 다시 적용하고 있습니다."
            : !stickyError.isEmpty ? stickyError
            : engine.active && !engine.paused && spaceCombos.contains(where: engine.switches) && !AXIsProcessTrusted() ? "조합 키를 쓰려면 접근성 권한을 허용하세요."
            : engine.active && result.selected == 0 && !engine.mappedSources.isEmpty ? "적용할 키보드 연결 대기 중"
            : window.isVisible && login.state == .on && SMAppService.mainApp.status == .requiresApproval ? "시스템 설정 → 로그인 항목에서 \(BuildKind.appName)를 허용하세요." : ""
    }
    var lastError = ""
    var stickyError = ""
    var repairFailed = false
    var sessionWasAway = false
    func report(_ error: Error) {
        if error is KeyboardError { refreshKeyboardState(); return }
        stickyError = error.localizedDescription; refreshStatus()
        enabled.toolTip = error.localizedDescription
        // A command gets the error back, and shows it once it is done unless asked not to.
        if let commandSession { commandSession.errors.append(error.localizedDescription); return }
        guard lastError != error.localizedDescription else { return }
        lastError = error.localizedDescription
        let alert = NSAlert(error: error)
        if window.isVisible { alert.beginSheetModal(for: window) } else { showSettings(); alert.beginSheetModal(for: window) }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if preparedToRelaunch { return .terminateNow }
        guard !engine.isUpdatingSettings else { return .terminateCancel }
        do {
            try engine.restoreSystem()
            stopKeyTap()
            timer?.invalidate()
            enabled.state = .off
            return .terminateNow
        } catch {
            report(error)
            do { try engine.resume() } catch { report(error) }
            return .terminateCancel
        }
    }
    @objc func quit() { NSApp.terminate(nil) }
}
