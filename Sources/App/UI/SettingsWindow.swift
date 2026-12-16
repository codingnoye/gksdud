import AppKit
import ServiceManagement

extension AppDelegate {
    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 384, height: 636), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = BuildKind.current.displayName; window.isReleasedWhenClosed = false
        window.delegate = self; window.hidesOnDeactivate = false; window.center()
        let content = window.contentView!
        func column() -> NSStackView {
            let view = NSStackView(); view.orientation = .vertical; view.alignment = .leading; view.spacing = 16
            view.translatesAutoresizingMaskIntoConstraints = false
            return view
        }
        func full(_ view: NSView, in stack: NSStackView) {
            stack.addArrangedSubview(view); view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        let root = column(); root.spacing = 28; content.addSubview(root)
        inputBadge.contentTintColor = .labelColor; inputBadge.imageScaling = .scaleProportionallyUpOrDown
        inputBadge.widthAnchor.constraint(equalToConstant: 36).isActive = true
        inputBadge.heightAnchor.constraint(equalToConstant: 34).isActive = true
        testInput.stringValue = engine.testInputText; testInput.delegate = self
        testInput.font = .monospacedSystemFont(ofSize: 21, weight: .medium)
        testInput.placeholderString = "한영 전환을 테스트해보세요"
        testInput.setAccessibilityLabel("한영 전환 테스트 입력창")
        testInput.cell?.isScrollable = true; testInput.cell?.wraps = false
        testInput.usesSingleLineMode = true; testInput.lineBreakMode = .byClipping
        testInput.heightAnchor.constraint(equalToConstant: 34).isActive = true
        // Otherwise AppKit may focus a selectable hint label first.
        window.initialFirstResponder = testInput
        let inputRow = NSStackView(views: [inputBadge, testInput]); inputRow.spacing = 12; inputRow.alignment = .centerY
        full(inputRow, in: root)
        testInput.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -48).isActive = true
        let host = NSView(); full(host, in: root)
        for _ in 0..<6 {
            let panel = column(); host.addSubview(panel)
            NSLayoutConstraint.activate([panel.leadingAnchor.constraint(equalTo: host.leadingAnchor), panel.trailingAnchor.constraint(equalTo: host.trailingAnchor), panel.bottomAnchor.constraint(lessThanOrEqualTo: host.bottomAnchor),
                tabPanels.count == 5 ? panel.centerYAnchor.constraint(equalTo: host.centerYAnchor) : panel.topAnchor.constraint(equalTo: host.topAnchor)])
            tabPanels.append(panel)
        }
        let tabs = NSStackView(); tabs.distribution = .fillEqually; tabs.spacing = 8
        tabs.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(tabs)
        for (index, title) in ["일반", "대소문자", "특수문자", "추가기능", "원격", BuildKind.appName].enumerated() {
            let button = NSButton(title: title, target: self, action: #selector(changeTab(_:)))
            button.tag = index; button.setButtonType(.toggle); button.bezelStyle = .regularSquare
            button.isBordered = false; button.imagePosition = .imageAbove; button.imageScaling = .scaleProportionallyDown
            button.font = .systemFont(ofSize: 10)
            button.image = index == 0 ? sourceMenuIcon(korean: true) : tabGlyph(["", "Aa", "⌥", "+", "⇄", "?"][index])
            button.setAccessibilityLabel(title + " 탭")
            tabs.addArrangedSubview(button); tabButtons.append(button)
        }
        let tabLine = NSBox(); tabLine.boxType = .separator
        tabLine.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(tabLine)
        status.font = .systemFont(ofSize: 11); status.textColor = .secondaryLabelColor
        status.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(status)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            root.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -8),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            status.bottomAnchor.constraint(equalTo: tabLine.topAnchor, constant: -8),
            tabLine.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tabLine.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tabLine.bottomAnchor.constraint(equalTo: tabs.topAnchor, constant: -5),
            tabs.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            tabs.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            tabs.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -5),
            tabs.heightAnchor.constraint(equalToConstant: 42)
        ])
        // `dims`: dimmed with the settings that need Accessibility.
        func hint(_ text: String, in panel: NSStackView, indent: CGFloat = 20, dims: Bool = true) {
            let label = NSTextField(wrappingLabelWithString: text)
            label.font = .systemFont(ofSize: 11); label.textColor = .secondaryLabelColor
            if dims { settingLabels.append((label, .secondaryLabelColor)) }
            label.translatesAutoresizingMaskIntoConstraints = false
            let container = NSView(); container.addSubview(label)
            if let last = panel.arrangedSubviews.last { panel.setCustomSpacing(6, after: last) }
            full(container, in: panel)
            NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: indent), label.trailingAnchor.constraint(equalTo: container.trailingAnchor), label.topAnchor.constraint(equalTo: container.topAnchor), label.bottomAnchor.constraint(equalTo: container.bottomAnchor)])
        }
        func separator(in panel: NSStackView) { let line = NSBox(); line.boxType = .separator; full(line, in: panel) }
        func heading(_ text: String, in panel: NSStackView, dims: Bool = true) {
            let label = NSTextField(labelWithString: text); label.font = .systemFont(ofSize: 13, weight: .semibold)
            panel.addArrangedSubview(label)
            if dims { settingLabels.append((label, .labelColor)) }
        }
        func row(_ title: String, _ views: [NSView], in panel: NSStackView) {
            let label = NSTextField(labelWithString: title); label.widthAnchor.constraint(equalToConstant: 95).isActive = true
            settingLabels.append((label, .labelColor))
            let row = NSStackView(views: [label] + views); row.spacing = 16; row.alignment = .centerY
            panel.addArrangedSubview(row)
        }
        // Permission, activation and login first, without a title; then the keys and the menu bar. Fewer rows than the
        // other tabs, so they get more room.
        let general = tabPanels[0]; general.spacing = 18
        func section(_ title: String) {
            general.setCustomSpacing(28, after: general.arrangedSubviews.last!); separator(in: general)
            general.setCustomSpacing(28, after: general.arrangedSubviews.last!); heading(title, in: general)
        }
        // Under the setting it needs.
        func indented(_ button: NSButton, in panel: NSStackView) {
            button.translatesAutoresizingMaskIntoConstraints = false
            let row = NSView(); row.addSubview(button)
            NSLayoutConstraint.activate([button.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 20),
                button.topAnchor.constraint(equalTo: row.topAnchor), button.bottomAnchor.constraint(equalTo: row.bottomAnchor)])
            full(row, in: panel)
        }
        pressAccess.target = self; pressAccess.action = #selector(requestPressAccess); pressAccess.bezelStyle = .rounded
        pressAccessRequired.font = .systemFont(ofSize: 11); pressAccessRequired.textColor = .systemOrange
        let accessRow = NSStackView(views: [pressAccess, pressAccessRequired]); accessRow.spacing = 8; accessRow.alignment = .centerY
        general.addArrangedSubview(accessRow)
        enabled.target = self; enabled.action = #selector(toggleEnabled); enabled.state = engine.active ? .on : .off
        keyboardWarning.font = .systemFont(ofSize: 11); keyboardWarning.textColor = .systemOrange
        let warningIcon = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: "경고")!)
        warningIcon.contentTintColor = .systemOrange
        warningIcon.widthAnchor.constraint(equalToConstant: 12).isActive = true
        keyboardWarningRow.addArrangedSubview(warningIcon); keyboardWarningRow.addArrangedSubview(keyboardWarning)
        keyboardWarningRow.alignment = .top; keyboardWarningRow.spacing = 5
        let activation = NSStackView(views: [enabled, keyboardWarningRow])
        activation.orientation = .vertical; activation.alignment = .leading; activation.spacing = 6
        full(activation, in: general); keyboardWarningRow.isHidden = true
        login.target = self; login.action = #selector(toggleLogin)
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        general.addArrangedSubview(login)
        section("한영 키")
        picker.show(engine.defaultSources)
        picker.onChange = { [weak self] _ in self?.selectionChanged() }
        let keyboards = advancedButton; keyboards.target = self; keyboards.action = #selector(showKeyboardSettings); keyboards.bezelStyle = .rounded
        let keysRow = NSStackView(views: [picker, keyboards]); keysRow.spacing = 8; keysRow.alignment = .centerY
        general.addArrangedSubview(keysRow)
        section("메뉴바")
        showInMenuBar.target = self; showInMenuBar.action = #selector(toggleHidden)
        showInMenuBar.state = engine.defaults.bool(forKey: "hidden") ? .off : .on
        general.addArrangedSubview(showInMenuBar)
        hint("⌘+드래그로 위치를 옮길 수 있어요.", in: general)
        replaceInputMenu.target = self; replaceInputMenu.action = #selector(toggleReplaceInputMenu)
        general.setCustomSpacing(12, after: general.arrangedSubviews.last!); indented(replaceInputMenu, in: general)
        iconCaseSwitch.target = self; iconCaseSwitch.action = #selector(toggleIconCase)
        iconCaseSwitch.state = engine.defaults.bool(forKey: "iconCase") ? .on : .off
        general.setCustomSpacing(12, after: general.arrangedSubviews.last!); indented(iconCaseSwitch, in: general)
        updateBadgeSwitch.target = self; updateBadgeSwitch.action = #selector(toggleUpdateBadge)
        updateBadgeSwitch.state = showsUpdateBadge ? .on : .off
        general.setCustomSpacing(12, after: general.arrangedSubviews.last!); indented(updateBadgeSwitch, in: general)
        general.setCustomSpacing(24, after: general.arrangedSubviews.last!)
        iconPicker.addItems(withTitles: ["한 / dud", "한 / A", "KO / EN", "ㅎuㅎ / dud"])
        iconPicker.selectItem(at: iconStyle); iconPicker.target = self; iconPicker.action = #selector(changeIconStyle)
        iconPicker.setAccessibilityLabel("메뉴바 아이콘 조합")
        for preview in [koreanPreview, englishPreview] {
            preview.widthAnchor.constraint(equalToConstant: 22).isActive = true
            preview.heightAnchor.constraint(equalToConstant: 20).isActive = true; preview.contentTintColor = .labelColor
        }
        koreanPreview.setAccessibilityLabel("한국어 아이콘 미리보기")
        englishPreview.setAccessibilityLabel("영어 아이콘 미리보기")
        row("아이콘", [iconPicker, koreanPreview, englishPreview], in: general)
        // Shown in the advanced settings sheet.
        targetPicker.addItems(withTitles: switchTargets.map(\.name)); targetPicker.selectItem(withTitle: engine.target.name)
        targetPicker.target = self; targetPicker.action = #selector(selectionChanged)
        let caps = tabPanels[1]
        heading("대소문자", in: caps)
        longPressSwitch.target = self; longPressSwitch.action = #selector(toggleFeature(_:))
        preserveCapsSwitch.target = self; preserveCapsSwitch.action = #selector(toggleFeature(_:))
        caps.addArrangedSubview(longPressSwitch)
        hint("누른 즉시 한영 전환, 길게 유지시 대소문자 전환", in: caps)
        caps.addArrangedSubview(preserveCapsSwitch)
        koreanCapsSwitch.target = self; koreanCapsSwitch.action = #selector(toggleFeature(_:))
        caps.setCustomSpacing(12, after: preserveCapsSwitch); indented(koreanCapsSwitch, in: caps)
        escapeSwitch.target = self; escapeSwitch.action = #selector(toggleFeature(_:))
        caps.setCustomSpacing(24, after: caps.arrangedSubviews.last!); caps.addArrangedSubview(escapeSwitch)
        let symbols = tabPanels[2]
        heading("특수문자", in: symbols)
        for (index, title) in ["영어처럼 특수문자 입력", "Option 문자 입력 차단"].enumerated() {
            let button = NSButton(checkboxWithTitle: title, target: self, action: #selector(changeSpecialMode(_:)))
            button.tag = index + 1; specialButtons.append(button); symbols.addArrangedSubview(button)
            hint(index == 0 ? "한글 상태에서도 ⌥8 → • 처럼 입력합니다." : "⌥+문자를 일반 문자로 입력합니다.", in: symbols)
        }
        backquoteSwitch.target = self; backquoteSwitch.action = #selector(toggleFeature(_:))
        symbols.addArrangedSubview(backquoteSwitch)
        hint("한글 상태에서도 영어처럼 ₩ 대신 `를 입력하고, ⌥+₩로 ₩를 입력합니다.", in: symbols)
        specialStatus.font = .systemFont(ofSize: 11); specialStatus.textColor = .secondaryLabelColor
        full(specialStatus, in: symbols)
        let extras = tabPanels[3]
        heading("다국어 및 추가 입력 소스 관리", in: extras)
        addedSources.install(in: extras)
        separator(in: extras)
        heading("앱 포커스 시 입력 소스 전환", in: extras)
        appSourcesSettings.install(in: extras)
        separator(in: extras)
        heading("실험실", in: extras)
        labSettings.install(in: extras)
        hint("실험적인 기능을 사용해볼 수 있습니다.", in: extras, indent: 0)
        separator(in: extras)
        // Installing needs no Accessibility, so this section never dims.
        heading("CLI", in: extras, dims: false)
        installCLI.target = self; installCLI.action = #selector(toggleCLI); installCLI.bezelStyle = .rounded
        let cliHelp = NSButton(title: "사용법", target: self, action: #selector(openCLIHelp)); cliHelp.bezelStyle = .rounded
        let cliRow = NSStackView(views: [installCLI, cliHelp]); cliRow.spacing = 8
        extras.addArrangedSubview(cliRow)
        hint("터미널, Hammerspoon 등에서 gksdud 명령으로 설정을 바꿀 수 있어요.", in: extras, indent: 0, dims: false)
        refreshCLIButton()
        let remote = tabPanels[4]
        heading("Tailscale로 동기화", in: remote)
        syncSettings.install(in: remote)
        hint("한영 전환 시 Tailscale 내의 다른 기기들도 전환합니다.", in: remote, indent: 0)
        separator(in: remote)
        heading("원격 데스크톱", in: remote)
        remoteCommandSwitch.target = self; remoteCommandSwitch.action = #selector(toggleFeature(_:))
        remote.addArrangedSubview(remoteCommandSwitch)
        hint("Parsec으로 원격 접속 중 ⌘로 전환합니다.(구조적으로 좌우 구분이 없습니다.) 원격 기기에서 켜 주세요.", in: remote)
        universalControlSwitch.target = self; universalControlSwitch.action = #selector(toggleFeature(_:))
        remote.addArrangedSubview(universalControlSwitch)
        hint("유니버설 컨트롤로 사용시 전환이 잘 안된다면, 원격 기기에서 켜 주세요.", in: remote)
        let about = tabPanels[5]; about.alignment = .centerX; about.spacing = 18
        let appIcon = NSImageView(image: NSApp.applicationIconImage)
        appIcon.widthAnchor.constraint(equalToConstant: 72).isActive = true
        appIcon.heightAnchor.constraint(equalToConstant: 72).isActive = true
        about.addArrangedSubview(appIcon)
        let name = NSTextField(labelWithString: BuildKind.current.displayName); name.font = .systemFont(ofSize: 20, weight: .semibold)
        about.setCustomSpacing(12, after: appIcon); about.addArrangedSubview(name)
        updateHeading.font = .systemFont(ofSize: 12); updateHeading.textColor = .secondaryLabelColor; updateHeading.alignment = .center
        about.setCustomSpacing(4, after: name); full(updateHeading, in: about)
        updateScroll.hasVerticalScroller = true; updateScroll.borderType = .bezelBorder
        updateScroll.heightAnchor.constraint(equalToConstant: 132).isActive = true
        updateSummary.isEditable = false; updateSummary.isSelectable = true
        updateSummary.font = .systemFont(ofSize: 12); updateSummary.textColor = .labelColor
        updateSummary.textContainerInset = NSSize(width: 8, height: 8)
        updateSummary.isHorizontallyResizable = false; updateSummary.isVerticallyResizable = true
        updateSummary.autoresizingMask = [.width]; updateSummary.textContainer?.widthTracksTextView = true
        updateScroll.documentView = updateSummary; full(updateScroll, in: about)
        updateButton.target = self; updateButton.action = #selector(performUpdate); updateButton.bezelStyle = .rounded
        checkUpdateButton.target = self; checkUpdateButton.action = #selector(checkForUpdates); checkUpdateButton.bezelStyle = .rounded
        channelPicker.addItems(withTitles: UpdateChannel.allCases.map(\.title))
        channelPicker.target = self; channelPicker.action = #selector(changeUpdateChannel)
        channelPicker.setAccessibilityLabel("업데이트 채널")
        let actions = NSStackView(views: [updateButton, checkUpdateButton, channelPicker]); actions.spacing = 10; about.addArrangedSubview(actions)
        updateStatus.font = .systemFont(ofSize: 11); updateStatus.textColor = .secondaryLabelColor; updateStatus.alignment = .center
        about.setCustomSpacing(8, after: actions); full(updateStatus, in: about)
        about.setCustomSpacing(28, after: updateStatus)
        func link(_ title: String, icon: String, template: Bool = true, action: Selector) -> NSButton {
            let button = NSButton(title: title, target: self, action: action); button.bezelStyle = .rounded
            if let url = Bundle.main.url(forResource: icon, withExtension: "svg"), let image = NSImage(contentsOf: url) {
                image.size = NSSize(width: 16, height: 16 * image.size.height / image.size.width); image.isTemplate = template
                button.image = image; button.imagePosition = .imageLeading
            }
            return button
        }
        let project = link("GitHub", icon: "github", action: #selector(openProject)); about.addArrangedSubview(project)
        about.setCustomSpacing(28, after: project); separator(in: about)
        let supportTitle = NSTextField(labelWithString: "후원하기"); supportTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        about.setCustomSpacing(20, after: about.arrangedSubviews.last!); about.addArrangedSubview(supportTitle)
        let supportNote = NSTextField(wrappingLabelWithString: "후원해주시면 큰 힘이 됩니다!")
        supportNote.font = .systemFont(ofSize: 11); supportNote.textColor = .secondaryLabelColor; supportNote.alignment = .center
        about.setCustomSpacing(6, after: supportTitle); about.addArrangedSubview(supportNote)
        about.setCustomSpacing(12, after: supportNote); about.addArrangedSubview(link("Fairy", icon: "fairy", template: false, action: #selector(openSupport)))
        selectTab(0); updatePressAccess(); refreshSpecialMode(); refreshUpdates(); refreshKeyboardState(); updateInputIndicator()
    }
    func tabGlyph(_ text: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 24, height: 20), flipped: false) { rect in
            let label = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 16, weight: .medium), .foregroundColor: NSColor.black])
            let size = label.size(); label.draw(at: NSPoint(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2)); return true
        }
        image.isTemplate = true; return image
    }
    // Up arrow in a circle, centered in the canvas so it lines up with the other menu icons.
    func updateGlyph(_ canvas: NSSize, color: NSColor? = nil) -> NSImage {
        let image = NSImage(size: canvas, flipped: false) { rect in
            let side = min(rect.width, rect.height, 15), line = max(side / 13, 0.9)
            let box = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
            (color ?? .black).set()
            let circle = NSBezierPath(ovalIn: box.insetBy(dx: line / 2 + 0.25, dy: line / 2 + 0.25)); circle.lineWidth = line; circle.stroke()
            let arrow = NSBezierPath(); arrow.lineWidth = line * 1.25; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
            let tip = box.minY + side * 0.74, wing = side * 0.2
            arrow.move(to: NSPoint(x: box.midX, y: box.minY + side * 0.27)); arrow.line(to: NSPoint(x: box.midX, y: tip))
            arrow.move(to: NSPoint(x: box.midX - wing, y: tip - wing)); arrow.line(to: NSPoint(x: box.midX, y: tip))
            arrow.line(to: NSPoint(x: box.midX + wing, y: tip - wing)); arrow.stroke()
            return true
        }
        image.isTemplate = color == nil; return image
    }
    @objc func changeTab(_ sender: NSButton) { selectTab(sender.tag) }
    func selectTab(_ index: Int) {
        guard tabPanels.indices.contains(index) else { return }
        selectedTab = index
        for (i, panel) in tabPanels.enumerated() {
            panel.isHidden = i != index; tabButtons[i].state = i == index ? .on : .off
            tabButtons[i].contentTintColor = i == index || (i == tabPanels.count - 1 && updates.available != nil) ? .controlAccentColor : .secondaryLabelColor
        }
    }
    @objc func showAbout() { showSettings(); selectTab(tabPanels.count - 1) }
    @objc func checkForUpdates() { installer.clearStatus(); updates.check(force: true) }
    @objc func changeUpdateChannel() {
        guard UpdateChannel.allCases.indices.contains(channelPicker.indexOfSelectedItem) else { return }
        installer.clearStatus(); updates.select(UpdateChannel.allCases[channelPicker.indexOfSelectedItem])
    }
    @objc func performUpdate() {
        guard let release = updates.available else { return }
        // The warnings of every version the update installs, such as permissions to allow again, are read first.
        let warnings = updates.warnings
        if !warnings.isEmpty {
            let alert = NSAlert(); alert.alertStyle = .warning
            alert.messageText = "업데이트 전에 확인해주세요"; alert.accessoryView = linkedLabel(warnings, width: 222)
            alert.addButton(withTitle: "업데이트 설치"); alert.addButton(withTitle: "취소")
            guard runAlert(alert) == .alertFirstButtonReturn, updates.available?.tag_name == release.tag_name else { return }
        }
        installer.start(release)
    }
    func installPreparedUpdate(_ prepared: PreparedUpdate) {
        do {
            guard !engine.isUpdatingSettings else { throw UpdateFailure("설정을 적용하고 있습니다. 잠시 후 다시 시도해주세요.") }
            optionInput.cancel()
            try engine.restoreSystem()
            try UpdateInstaller.launchHelper(prepared)
            preparedToRelaunch = true; stopKeyTap(); timer?.invalidate(); updateTimer?.invalidate()
            NSApp.terminate(nil)
        } catch {
            try? FileManager.default.removeItem(at: prepared.directory)
            installer.fail(error)
            do { try engine.resume() } catch { report(error) }
            repair()
        }
    }
    // Release notes text whose links open in the browser.
    func linkedText(_ text: String, size: CGFloat) -> NSAttributedString {
        let (plain, links) = AppRelease.links(text)
        // Korean wraps between words, as in labels.
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakStrategy = .standard
        let result = NSMutableAttributedString(string: plain, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
        for link in links { result.addAttribute(.link, value: link.url, range: link.range) }
        return result
    }
    // An alert's text that can hold links, which its informative text cannot.
    func linkedLabel(_ text: String, width: CGFloat) -> NSTextView {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        view.isEditable = false; view.isSelectable = true; view.drawsBackground = false
        view.textContainerInset = .zero; view.textContainer?.lineFragmentPadding = 3  // lines up with the alert's title
        view.textStorage?.setAttributedString(linkedText(text, size: NSFont.systemFontSize))
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        view.frame.size.height = ceil(view.layoutManager!.usedRect(for: view.textContainer!).height)
        return view
    }
    @objc func openSupport() { NSWorkspace.shared.open(URL(string: "https://fairy.hada.io/@gksdud")!) }
    @objc func openProject() { NSWorkspace.shared.open(URL(string: "https://github.com/codingnoye/gksdud")!) }
    func refreshUpdates() {
        let release = updates.available
        tabButtons.last?.image = release == nil ? tabGlyph("?") : updateGlyph(NSSize(width: 24, height: 20), color: .controlAccentColor)
        selectTab(selectedTab)
        tabButtons.last?.setAccessibilityLabel(release == nil ? "\(BuildKind.appName) 탭" : "\(BuildKind.appName) 탭, 업데이트 가능")
        for entry in item?.menu?.items ?? [] where entry.action == #selector(showAbout) { entry.isHidden = updates.announced == nil }
        let arrow = showsUpdateBadge && updates.announced != nil
        if updateArrow != arrow { updateArrow = arrow; showIndicator() }
        channelPicker.selectItem(at: UpdateChannel.allCases.firstIndex(of: updates.channel) ?? 0)
        channelPicker.isEnabled = !installer.busy
        let latest = release.map { " → v\($0.versionString)" } ?? ""
        updateHeading.stringValue = "v\(updates.installedVersion)\(latest)"
        updateSummary.textStorage?.setAttributedString(linkedText(updates.summary, size: 12))
        updateScroll.isHidden = release == nil
        updateButton.isHidden = release == nil
        updateButton.isEnabled = !installer.busy
        checkUpdateButton.isEnabled = !updates.checking && !installer.busy
        if !installer.status.isEmpty { updateStatus.stringValue = installer.status }
        else if updates.checking { updateStatus.stringValue = "업데이트 확인 중…" }
        else if let error = updates.error { updateStatus.stringValue = error }
        else if let date = updates.lastChecked {
            updateStatus.stringValue = "마지막 확인 \(DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .short))"
        } else { updateStatus.stringValue = "" }
    }
    func updatePressAccess() {
        addedSources.refresh()
        appSourcesSettings.refresh()
        labSettings.refresh()
        syncSettings.refresh()
        let trusted = engine.accessibilityTrusted()
        // Switching needs the tap, so without Accessibility only the permission button and the gksdud tab can be used.
        for control: NSControl in [enabled, login, showInMenuBar, iconPicker, picker, advancedButton] + specialButtons { control.isEnabled = trusted }
        // Only this app's icon can replace the Mac input menu.
        replaceInputMenu.state = engine.replacesInputMenu ? .on : .off
        replaceInputMenu.isEnabled = trusted && showInMenuBar.state == .on
        iconCaseSwitch.state = engine.defaults.bool(forKey: "iconCase") ? .on : .off
        iconCaseSwitch.isEnabled = trusted && showInMenuBar.state == .on
        updateBadgeSwitch.state = showsUpdateBadge ? .on : .off
        // The arrow shows without Accessibility too, so it can be turned off without it.
        updateBadgeSwitch.isEnabled = showInMenuBar.state == .on
        for preview in [koreanPreview, englishPreview] { preview.contentTintColor = trusted ? .labelColor : .disabledControlTextColor }
        for (label, color) in settingLabels { label.textColor = trusted ? color : .disabledControlTextColor }
        let ready = keyTap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false
        pressAccess.title = trusted ? "권한 허용 완료" : "접근성 권한 허용"
        pressAccess.isEnabled = !trusted
        pressAccessRequired.isHidden = trusted
        longPressSwitch.state = trusted && engine.longPressCapsLock ? .on : .off
        longPressSwitch.isEnabled = trusted
        preserveCapsSwitch.state = trusted && engine.preserveCapsLock ? .on : .off
        preserveCapsSwitch.isEnabled = trusted
        preserveCapsSwitch.toolTip = switchErrors[preserveCapsSwitch] ?? "영어의 대소문자 상태를 기억해 한글에서 영어로 돌아올 때 복원합니다. 길게 누르기와 별도로 설정할 수 있습니다."
        longPressSwitch.toolTip = !trusted ? accessibilityHint : switchErrors[longPressSwitch] ?? "선택한 한영 키를 0.5초 누르면 영어로 전환하고 Caps Lock을 켜거나 끕니다."
        // Caps Lock used as a Korean/English key cannot also turn on uppercase; choosing it turns this off after a warning.
        // It changes the case that preservation keeps, so it works only with preservation.
        let capsTaken = engine.capsLockSwitches()
        koreanCapsSwitch.state = trusted && engine.koreanCapsLock ? .on : .off
        koreanCapsSwitch.isEnabled = trusted && engine.preserveCapsLock && !capsTaken
        koreanCapsSwitch.toolTip = !trusted ? accessibilityHint : capsTaken ? "Caps Lock을 한영 키로 사용하는 동안은 쓸 수 없습니다."
            : !engine.preserveCapsLock ? "대소문자 보존을 켜야 쓸 수 있습니다." : "2벌식에서 한영 전환 없이, 영어로 돌아왔을 때의 대소문자를 바꿉니다."
        escapeSwitch.state = trusted && engine.escapeToEnglish ? .on : .off
        escapeSwitch.isEnabled = trusted
        escapeSwitch.toolTip = trusted ? switchErrors[escapeSwitch] : accessibilityHint
        backquoteSwitch.state = trusted && engine.swapBackquote ? .on : .off
        backquoteSwitch.isEnabled = trusted
        backquoteSwitch.toolTip = trusted ? switchErrors[backquoteSwitch] : accessibilityHint
        universalControlSwitch.state = trusted && engine.universalControlCompat ? .on : .off
        universalControlSwitch.isEnabled = trusted
        remoteCommandSwitch.state = trusted && engine.remoteCommand ? .on : .off
        remoteCommandSwitch.isEnabled = trusted
        remoteCommandSwitch.toolTip = trusted ? nil : accessibilityHint
        universalControlSwitch.toolTip = trusted ? nil : accessibilityHint
        pressAccess.toolTip = trusted && engine.active && !ready ? "권한 반영을 기다리는 중입니다. 계속 전환되지 않으면 앱을 다시 실행하세요."
            : "키를 누르는 순간 전환하려면 접근성 권한이 필요합니다."
    }
    // Each checkbox saves its own preference; the tap starts or stops with them.
    @objc func toggleFeature(_ sender: NSButton) {
        let keys: [NSButton: String] = [longPressSwitch: "longPressCapsLock",
            preserveCapsSwitch: "preserveCapsLock", koreanCapsSwitch: "koreanCapsLock", escapeSwitch: "escapeToEnglish",
            backquoteSwitch: "swapBackquote", universalControlSwitch: "universalControlCompat", remoteCommandSwitch: "remoteCommand"]
        guard let key = keys[sender] else { return }
        cancelLongPress()
        switchErrors[sender] = nil
        let koreanCaps = koreanCapsActive
        engine.defaults.set(sender.state == .on, forKey: key)
        if sender === preserveCapsSwitch { turnOffUnusedKoreanCaps() }
        ensureKeyTap()
        if koreanCaps { releaseKoreanCaps() }
    }
    // Caps Lock in Korean works only with preservation, so it goes off with it; left on, it would still warn when Caps Lock
    // becomes a Korean/English key or a source's key.
    func turnOffUnusedKoreanCaps() {
        if !engine.preserveCapsLock { engine.defaults.set(false, forKey: "koreanCapsLock") }
    }
    @objc func showKeyboardSettings() {
        repair()
        if keyboardSettings == nil {
            keyboardSettings = KeyboardSettingsController(engine: engine, targetPicker: targetPicker, sourcesChanged: { [weak self] keys in
                self?.picker.show(keys); self?.selectionChanged()
            }, confirm: { [weak self] keyboards in self?.confirmKeyboardChange(keyboards) ?? true }) { [weak self] in self?.repair() }
        }
        keyboardSettings?.show(on: window)
    }
    // The keyboard sheet saves a change before this check and undoes it on false.
    func confirmKeyboardChange(_ keyboards: Set<String>) -> Bool {
        guard confirmCapsLockKey(engine.capsLockSwitches()), confirmSourceKeys(),
              !engine.active || confirmMapping(engine.defaultSources, target: engine.target, only: keyboards) else { return false }
        releaseKoreanCapsLock(); releaseSourceKeys()
        return true
    }
    func refreshKeyboardState() {
        let warning = engine.keyboards.warning
        keyboardWarning.stringValue = warning ?? ""
        keyboardWarning.toolTip = engine.keyboards.warningDetails
        keyboardWarningRow.isHidden = warning == nil
        warningBadge.isHidden = warning == nil
        enabled.toolTip = warning
        keyboardSettings?.refresh()
        updateInputIndicator()
    }
    @objc func toggleHidden() {
        engine.defaults.set(showInMenuBar.state == .off, forKey: "hidden")
        updateMenu(); updatePressAccess(); updateInputIndicator()
        if engine.active { do { try engine.updateSystemInputMenu() } catch { report(error) } }
    }
    @objc func toggleReplaceInputMenu() {
        engine.defaults.set(replaceInputMenu.state == .on, forKey: "replaceInputMenu")
        if engine.active { do { try engine.updateSystemInputMenu() } catch { report(error) } }
    }
    @objc func toggleLogin() {
        do {
            if login.state == .on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            stickyError = ""; refreshStatus()
        } catch { login.state = SMAppService.mainApp.status == .enabled ? .on : .off; report(error) }
    }
    func resetSelection() {
        picker.show(engine.defaultSources)
        targetPicker.selectItem(withTitle: engine.target.name)
        enabled.state = engine.active ? .on : .off
    }
    @objc func toggleEnabled() {
        guard !engine.isUpdatingSettings else { resetSelection(); return }
        if enabled.state == .on { engine.paused = false; applyNow() }
        else { restoreNow() }
    }
    @objc func selectionChanged() {
        guard !engine.isUpdatingSettings else { resetSelection(); return }
        cancelLongPress()
        guard confirmCapsLockKey(engine.capsLockSwitches(picker.selection)), confirmSourceKeys(picker.selection) else { resetSelection(); return }
        if enabled.state == .on { applyNow() }
        else {
            if let keys = picker.selection { engine.defaultSources = keys }
            engine.defaults.set(switchTargets[targetPicker.indexOfSelectedItem].name, forKey: "target")
        }
        releaseKoreanCapsLock(); releaseSourceKeys()
    }
    // False keeps the old keys.
    func confirmCapsLockKey(_ taken: Bool, as role: String = "한영 키") -> Bool {
        // The saved choice: the keyboard sheet asks after saving the new keys, which already pause it.
        guard taken, engine.defaults.bool(forKey: "koreanCapsLock") else { return true }
        let alert = NSAlert(); alert.messageText = "Caps Lock을 \(role)로 사용합니다."
        alert.informativeText = "'\(koreanCapsSwitch.title)' 기능이 꺼집니다."
        alert.addButton(withTitle: "변경"); alert.addButton(withTitle: "취소")
        return runAlert(alert) == .alertFirstButtonReturn
    }
    // Caps Lock in Korean goes off only once Caps Lock is saved as a Korean/English key, so a later warning that
    // cancels the change keeps it.
    func releaseKoreanCapsLock() {
        if engine.defaults.bool(forKey: "koreanCapsLock") && engine.capsLockSwitches() {
            engine.defaults.set(false, forKey: "koreanCapsLock")
            releaseKoreanCaps()
        }
        updatePressAccess()
    }
    func confirmMapping(_ keys: [UInt64], target: TargetKey, only keyboards: Set<String>? = nil) -> Bool {
        if engine.targetInUse(keys, target: target, only: keyboards) {
            let alert = NSAlert(); alert.messageText = "\(target.name)은 다른 키 매핑에서 사용 중입니다."
            alert.informativeText = "다른 앱과 충돌할 수 있습니다. 대상 키를 바꿔주세요."
            _ = runAlert(alert); return false
        }
        if let key = engine.conflict(keys, target: target, only: keyboards) {
            let alert = NSAlert(); alert.messageText = "\(sourceName(key))에 다른 매핑이 있습니다."
            alert.informativeText = "선택한 키를 한영 전환 전용으로 바꿉니다. 다른 앱에서도 이 키의 재매핑을 꺼주세요. 기존 매핑은 해제 시 복원됩니다."
            alert.addButton(withTitle: "변경"); alert.addButton(withTitle: "취소")
            return runAlert(alert) == .alertFirstButtonReturn
        }
        return true
    }
}
