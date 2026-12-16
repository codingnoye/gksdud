import AppKit
import Carbon
import ServiceManagement

// The menu bar icon and its menu.

// The text of a menu bar icon style; the character style draws a face instead. `upper` is the English case to show, or
// nil for English as it always looked. Only English shows the case.
func iconLabel(style: Int, korean: Bool, upper: Bool? = nil) -> String {
    if korean { return style == 2 ? "KO" : "한" }
    switch style {
    case 0: return upper == true ? "DuD" : "dud"
    case 1: return upper == false ? "a" : "A"
    default: return upper == false ? "en" : "EN"
    }
}

// The case English icons show: the lock while English is current, and elsewhere the case preservation restores on the
// way back, or the lock without it.
func englishIconCase(inEnglish: Bool, lock: Bool, restores: @autoclosure () -> Bool?) -> Bool { inEnglish ? lock : restores() ?? lock }

extension AppDelegate {
    func updateMenu() {
        if showInMenuBar.state == .off { if let item { NSStatusBar.system.removeStatusItem(item) }; item = nil; return }
        guard item == nil else { return }
        item = NSStatusBar.system.statusItem(withLength: 28)
        item?.button?.font = .systemFont(ofSize: 13, weight: .medium)
        if let button = item?.button {
            warningBadge.removeFromSuperview()
            warningBadge.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(warningBadge)
            NSLayoutConstraint.activate([
                warningBadge.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 1),
                warningBadge.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -1),
                warningBadge.widthAnchor.constraint(equalToConstant: 9),
                warningBadge.heightAnchor.constraint(equalToConstant: 9)
            ])
            warningBadge.isHidden = engine.keyboards.warning == nil
        }
        updateArrow = showsUpdateBadge && updates.announced != nil
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        let brandEntry = NSMenuItem(title: BuildKind.current.displayName, action: #selector(menuBrand), keyEquivalent: "")
        brandEntry.attributedTitle = NSAttributedString(string: BuildKind.current.displayName, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .heavy), .kern: 0.6])
        brandEntry.image = DudIcon.badge(korean: false)
        brandEntry.target = self
        brandEntry.isEnabled = true
        menu.addItem(brandEntry)
        let updateEntry = NSMenuItem(title: "업데이트 가능", action: #selector(showAbout), keyEquivalent: "")
        updateEntry.target = self
        updateEntry.image = updateGlyph(NSSize(width: 22, height: 20))
        updateEntry.isHidden = updates.announced == nil
        menu.addItem(updateEntry)
        menu.addItem(NSMenuItem.separator())
        let koreanEntry = menu.addItem(withTitle: "한국어", action: #selector(selectKorean), keyEquivalent: "")
        koreanEntry.target = self; koreanEntry.image = sourceMenuIcon(korean: true)
        let englishEntry = menu.addItem(withTitle: "영어", action: #selector(selectEnglish), keyEquivalent: "")
        englishEntry.target = self; englishEntry.image = sourceMenuIcon(korean: false)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "활성화", action: #selector(menuEnabled), keyEquivalent: "").target = self
        menu.addItem(withTitle: "로그인 시 시작", action: #selector(menuLogin), keyEquivalent: "").target = self
        menu.addItem(withTitle: "메뉴바에 표시", action: #selector(menuHidden), keyEquivalent: "").target = self
        menu.addItem(NSMenuItem.separator())
        let settingsEntry = menu.addItem(withTitle: "설정..", action: #selector(showSettings), keyEquivalent: ",")
        settingsEntry.target = self
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "종료", action: #selector(quit), keyEquivalent: "q").target = self
        item?.menu = menu
        updateInputIndicator()
    }
    @objc func menuBrand() { showAbout() }
    // The Korean or English icon of the chosen style. `upper` is the English case, nil without the case option.
    func sourceMenuIcon(korean: Bool, upper: Bool? = nil) -> NSImage {
        let style = iconStyle, upper = korean ? nil : upper
        guard style == 3 else { return badgeImage(label: iconLabel(style: style, korean: korean, upper: upper), filled: korean) }
        let key = "face|\(korean)|\(upper == true)"
        if let image = iconCache[key] { return image }
        let image = DudIcon.badge(korean: korean, upper: upper == true)
        iconCache[key] = image
        return image
    }
    @objc func changeIconStyle() {
        engine.defaults.set(iconPicker.indexOfSelectedItem, forKey: "iconStyle")
        updateInputIndicator()
    }
    @objc func toggleIconCase() {
        engine.defaults.set(iconCaseSwitch.state == .on, forKey: "iconCase")
        updateInputIndicator()
    }
    @objc func toggleUpdateBadge() {
        engine.defaults.set(updateBadgeSwitch.state == .on, forKey: "updateBadge")
        refreshUpdates()
    }
    func withUpdateArrow(_ icon: NSImage) -> NSImage {
        if let arrowIcon, arrowIcon.base === icon { return arrowIcon.image }
        let image = NSImage(size: icon.size, flipped: false) { rect in
            // In a layer of its own, so cutting out reaches only the icon, not what it is drawn over.
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            NSGraphicsContext.saveGraphicsState(); context.beginTransparencyLayer(auxiliaryInfo: nil)
            defer { context.endTransparencyLayer(); NSGraphicsContext.restoreGraphicsState() }
            icon.draw(in: rect)
            let radius = min(4.25, min(rect.width, rect.height) * 0.22), center = NSPoint(x: rect.maxX - radius, y: rect.minY + radius)
            func circle(_ r: CGFloat) -> NSBezierPath { NSBezierPath(ovalIn: NSRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)) }
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            circle(radius + 1.25).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            (icon.isTemplate ? NSColor.black : NSColor.labelColor).setFill(); circle(radius).fill()
            let arrow = NSBezierPath(); arrow.lineWidth = 1.2; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
            let tip = center.y + radius * 0.55, wing = radius * 0.45
            arrow.move(to: NSPoint(x: center.x, y: center.y - radius * 0.55)); arrow.line(to: NSPoint(x: center.x, y: tip))
            arrow.move(to: NSPoint(x: center.x - wing, y: tip - wing)); arrow.line(to: NSPoint(x: center.x, y: tip)); arrow.line(to: NSPoint(x: center.x + wing, y: tip - wing))
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            arrow.stroke()
            return true
        }
        image.isTemplate = icon.isTemplate
        arrowIcon = (icon, image)
        return image
    }
    func badgeImage(label: String, filled: Bool) -> NSImage {
        let key = "\(filled)|\(label)"
        if let image = iconCache[key] { return image }
        let image = NSImage(size: NSSize(width: 22, height: 20), flipped: false) { rect in
            let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 1.25), xRadius: 3, yRadius: 3)
            NSColor.black.set()
            if filled { shape.fill() } else { shape.lineWidth = 0.8; shape.stroke() }
            let text = NSAttributedString(string: label, attributes: [
                .font: NSFont.systemFont(ofSize: label.count == 1 ? 11.5 : label.count == 2 ? 9 : 8, weight: .semibold), .foregroundColor: NSColor.black
            ])
            let size = text.size()
            let origin = NSPoint(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2)
            if filled {
                let mask = NSImage(size: rect.size, flipped: false) { _ in text.draw(at: origin); return true }
                mask.draw(in: rect, from: .zero, operation: .destinationOut, fraction: 1)
            } else { text.draw(at: origin) }
            return true
        }
        image.isTemplate = true
        iconCache[key] = image
        return image
    }
    func updateInputIndicator() {
        // The Option-character round trip selects English for a moment; didFinish refreshes afterwards. Meanwhile the source
        // last read shows, in the style chosen now.
        guard !optionInput.busy, switchLanding == nil, let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            showIndicator(); return
        }
        let source = Self.sourceIdentity(current) ?? InputSourceIdentity(id: "", language: language(current))
        let badge = isKorean(source) || isEnglish(source) ? "" : sourceBadgeLabel(source.language, position: sourcePosition(source.id))
        indicator = (source, badge)
        showIndicator()
        syncObserved(source)
    }
    // Shows `indicator` without asking macOS again, as a Caps Lock change does.
    func showIndicator() {
        let upper = englishCase()
        refreshSourceIcons(current: indicator?.source, englishUpper: upper)
        guard let (source, other) = indicator else { return }
        let korean = isKorean(source), english = isEnglish(source)
        // Let the status bar resolve contrast, including its initial appearance and highlighting.
        let badge = korean || english ? sourceMenuIcon(korean: korean, upper: upper) : cachedNativeIcon(source.id) ?? badgeImage(label: other, filled: false)
        let name = korean ? "한국어" : english ? "영어" : other
        if inputBadge.image !== badge { inputBadge.image = badge; inputBadge.setAccessibilityLabel("현재 입력: \(name)") }
        if tabButtons.first?.image !== badge { tabButtons.first?.image = badge }
        guard let button = item?.button else { return }
        let shown = updateArrow ? withUpdateArrow(badge) : badge
        if button.image !== shown { button.title = ""; button.image = shown; button.imagePosition = .imageOnly }
        let warning = engine.keyboards.warning.map { ", \($0)" } ?? ""
        let update = updateArrow ? ", 업데이트 가능" : ""
        let spoken = "\(BuildKind.current.displayName), 현재 입력 \(name)\(warning)\(update)"
        // No tool tip: from macOS 27.2 a status item's tool tip can stay on screen, and moves to the pointer as it changes.
        if button.accessibilityLabel() != spoken { button.setAccessibilityLabel(spoken) }
    }
    // The Korean and English icons elsewhere: the menu, which also checks the current source, the previews and the added
    // sources.
    func refreshSourceIcons(current: InputSourceIdentity?, englishUpper: Bool?) {
        let korean = sourceMenuIcon(korean: true), english = sourceMenuIcon(korean: false, upper: englishUpper)
        if koreanPreview.image !== korean { koreanPreview.image = korean }
        if englishPreview.image !== english { englishPreview.image = english }
        for entry in item?.menu?.items ?? [] {
            switch entry.action {
            case #selector(selectKorean):
                if entry.image !== korean { entry.image = korean }
                if let current { entry.state = isKorean(current) ? .on : .off }
            case #selector(selectEnglish):
                if entry.image !== english { entry.image = english }
                if let current { entry.state = isEnglish(current) ? .on : .off }
            case #selector(selectAddedSource(_:)):
                if let current { entry.state = entry.representedObject as? String == current.id ? .on : .off }
            default: break
            }
        }
        addedSources.showEnglishIcon(english)
    }
    // The case English icons show, nil with the option off.
    func englishCase() -> Bool? {
        guard showsIconCase else { return nil }
        let inEnglish = indicator.map { isEnglish($0.source) } ?? true
        return englishIconCase(inEnglish: inEnglish, lock: currentCaps,
            restores: self.capsPreservationActive ? self.englishCaps.target(english: true) : nil)
    }
    func selectLanguage(_ prefix: String) {
        appSourceFocus.cancel(); cancelSourceSwitch(discardKeys: true)
        if let chosen = menuLanguageSource(prefix), let source = Self.sourceForID(chosen.id) {
            rememberCapsBeforeSwitch(); syncAnnounce(chosen); _ = TISSelectInputSource(source)
        }
        updateInputIndicator()
    }
    @objc func selectKorean() { selectLanguage("ko") }
    @objc func selectEnglish() { selectLanguage("en") }
    @objc func menuEnabled() {
        // A pause from the command line shows here as off, and turns back on from here.
        if engine.active && engine.paused { setPaused(false); return }
        enabled.state = engine.active ? .off : .on; toggleEnabled()
    }
    @objc func menuLogin() { login.state = SMAppService.mainApp.status == .enabled ? .off : .on; toggleLogin() }
    @objc func menuHidden() { showInMenuBar.state = showInMenuBar.state == .on ? .off : .on; toggleHidden() }
    @objc func showSettings() { if !window.isVisible { selectTab(0) }; refreshCLIButton(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
}
