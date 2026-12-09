import AppKit
import Carbon

// Experiments: settings that stay off until turned on, all in one sheet. One that grows up moves out with the same key.
struct LabFeature: Equatable {
    let key: String
    let title: String
    let hint: String
    static let telegramEnter = LabFeature(key: "telegramEnter", title: "텔레그램 한글 조합중 Enter 보정",
                                          hint: "한글 조합 중 Enter를 누르면 전송되지 않고 줄바꿈되는 문제를 개선합니다.")
    static let all = [telegramEnter]
}

// Telegram for macOS asks for marked text before it gives Return to the input method, so Return with a Hangul composition
// open adds a line instead of sending. An arrow commits the composition first.
struct TelegramEnter {
    static let bundleID = "ru.keepcoder.Telegram"
    // Whether the Korean input method probably has a composition open; only that, never the text. A letter opens one,
    // deleting can leave a shorter one, any other key or a click ends it.
    private(set) var composing = false
    mutating func reset() { composing = false }
    // The strokes to post in place of a key-down, nil to let it through. Shift+Return stays a newline.
    mutating func handle(_ event: CGEvent, korean: Bool, marker: Int64) -> [CGEvent]? {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let plain = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
        if composing && plain && !event.flags.contains(.maskShift) && event.getIntegerValueField(.keyboardEventAutorepeat) == 0
            && (code == Int64(kVK_Return) || code == Int64(kVK_ANSI_KeypadEnter)) {
            composing = false
            return Self.pulse(from: event, marker: marker)
        }
        if !korean || !plain {
            composing = false
        } else if OptionKeyPolicy.letters.contains(code) {
            composing = true
        } else if code != Int64(kVK_Delete) && code != Int64(kVK_ForwardDelete) {
            composing = false
        }
        return nil
    }
    // Left commits the marked text and Right puts the caret back, so a Return that adds a line adds it where it was.
    static func pulse(from event: CGEvent, marker: Int64) -> [CGEvent]? {
        let arrows = [(kVK_LeftArrow, true), (kVK_LeftArrow, false), (kVK_RightArrow, true), (kVK_RightArrow, false)]
            .compactMap { CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode($0.0), keyDown: $0.1) }
        guard arrows.count == 4, let enter = event.copy() else { return nil }
        for arrow in arrows { arrow.flags = event.flags.intersection(.maskAlphaShift) }
        for stroke in arrows + [enter] { stroke.setIntegerValueField(.eventSourceUserData, value: marker) }
        return arrows + [enter]
    }
}

extension AppDelegate {
    func setLab(_ feature: LabFeature, on: Bool) {
        engine.defaults.set(on, forKey: feature.key)
        telegramComposition.reset()
        labSettings.refresh()
    }
}

private final class LabSwitch: NSButton { var feature = LabFeature.telegramEnter }

// The list looks like the apps in 앱별 설정.
final class LabSettings: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    unowned let owner: AppDelegate
    let edit = NSButton(title: "기능 목록", target: nil, action: nil)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    let table = NSTableView()
    private var signature = ""
    private var installed = false

    init(owner: AppDelegate) { self.owner = owner; super.init() }
    func install(in panel: NSStackView) {
        edit.target = self; edit.action = #selector(showSheet); edit.bezelStyle = .rounded
        panel.addArrangedSubview(edit)
        buildSheet(); installed = true; refresh()
    }
    private func buildSheet() {
        window.title = "실험실"; window.isReleasedWhenClosed = false
        let title = NSTextField(labelWithString: "실험실")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("lab")); column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil; table.style = .fullWidth; table.rowHeight = 50; table.intercellSpacing = .zero
        table.usesAlternatingRowBackgroundColors = true; table.selectionHighlightStyle = .none
        table.allowsColumnReordering = false; table.allowsColumnResizing = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self; table.delegate = self
        table.setAccessibilityLabel("실험실 기능")
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let list = NSBox(); list.boxType = .custom; list.titlePosition = .noTitle
        list.cornerRadius = 7; list.borderWidth = 1; list.borderColor = .separatorColor; list.fillColor = .controlBackgroundColor
        list.contentViewMargins = .zero
        scroll.translatesAutoresizingMaskIntoConstraints = false; list.contentView!.addSubview(scroll)
        let done = NSButton(title: "완료", target: self, action: #selector(closeSheet)); done.bezelStyle = .rounded; done.keyEquivalent = "\r"
        let content = window.contentView!
        for view in [title, list, done] { view.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(view) }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: list.contentView!.leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: list.contentView!.trailingAnchor, constant: -1),
            scroll.topAnchor.constraint(equalTo: list.contentView!.topAnchor, constant: 1),
            scroll.bottomAnchor.constraint(equalTo: list.contentView!.bottomAnchor, constant: -1),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            list.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 16),
            list.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            list.bottomAnchor.constraint(equalTo: done.topAnchor, constant: -18),
            done.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            done.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            done.widthAnchor.constraint(greaterThanOrEqualToConstant: 72)
        ])
    }
    // Repair calls this every second, and the list reloads only when it changed.
    func refresh() {
        guard installed else { return }
        let trusted = owner.engine.accessibilityTrusted()
        edit.isEnabled = trusted
        let signature = "\(LabFeature.all.map { owner.engine.defaults.bool(forKey: $0.key) })\(trusted)"
        if self.signature != signature { self.signature = signature; table.reloadData() }
    }
    @objc func showSheet() { refresh(); owner.window.beginSheet(window) }
    @objc func closeSheet() { owner.window.endSheet(window); window.orderOut(nil) }
    @objc private func toggle(_ sender: LabSwitch) { owner.setLab(sender.feature, on: sender.state == .on) }
    func numberOfRows(in tableView: NSTableView) -> Int { LabFeature.all.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard LabFeature.all.indices.contains(row) else { return nil }
        let feature = LabFeature.all[row], cell = NSTableCellView()
        let toggle = LabSwitch(checkboxWithTitle: feature.title, target: self, action: #selector(toggle(_:)))
        toggle.feature = feature; toggle.state = owner.engine.defaults.bool(forKey: feature.key) ? .on : .off
        toggle.isEnabled = owner.engine.accessibilityTrusted()
        let hint = NSTextField(wrappingLabelWithString: feature.hint)
        hint.font = .systemFont(ofSize: 11); hint.textColor = toggle.isEnabled ? .secondaryLabelColor : .disabledControlTextColor
        let labels = NSStackView(views: [toggle, hint]); labels.orientation = .vertical; labels.alignment = .leading; labels.spacing = 3
        labels.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(labels)
        NSLayoutConstraint.activate([
            labels.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 12), labels.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            labels.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -12),
            hint.leadingAnchor.constraint(equalTo: toggle.leadingAnchor, constant: 20)
        ])
        return cell
    }
}

#if TESTS
func runLabTests() {
    func key(_ code: Int, flags: CGEventFlags = [], down: Bool = true, repeated: Bool = false) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)!
        event.flags = flags; event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
        return event
    }
    let marker: Int64 = 77
    var enter = TelegramEnter()
    func type(_ code: Int, korean: Bool = true, flags: CGEventFlags = []) -> Bool {
        enter.handle(key(code, flags: flags), korean: korean, marker: marker) == nil && enter.composing
    }
    precondition(enter.handle(key(kVK_Return), korean: true, marker: marker) == nil, "Nothing open, Return goes on")
    precondition(type(kVK_ANSI_R) && type(kVK_ANSI_K, flags: .maskShift), "A letter opens one, Shift keeps it")
    precondition(!type(kVK_Space) && type(kVK_ANSI_R) && type(kVK_Delete) && type(kVK_ForwardDelete), "Space ends it, deleting keeps it")
    precondition(!type(kVK_Delete, flags: .maskCommand) && type(kVK_ANSI_R) && !type(kVK_RightArrow), "Command or an arrow ends it")
    precondition(type(kVK_ANSI_R) && !type(kVK_ANSI_R, korean: false), "English has none")
    for (flags, repeated) in [(CGEventFlags.maskShift, false), (.maskCommand, false), (.maskAlternate, false), ([], true)] {
        _ = type(kVK_ANSI_R)
        precondition(enter.handle(key(kVK_Return, flags: flags, repeated: repeated), korean: true, marker: marker) == nil,
                     "Shift+Return is a newline, other combinations and repeats go on")
    }
    _ = type(kVK_ANSI_R)
    let caps = key(kVK_ANSI_KeypadEnter, flags: .maskAlphaShift)
    guard let pulse = enter.handle(caps, korean: true, marker: marker) else { preconditionFailure("Return with a composition") }
    precondition(!enter.composing)
    precondition(pulse.map(\.type) == [.keyDown, .keyUp, .keyDown, .keyUp, .keyDown]
        && pulse.map { Int($0.getIntegerValueField(.keyboardEventKeycode)) } == [kVK_LeftArrow, kVK_LeftArrow, kVK_RightArrow, kVK_RightArrow, kVK_ANSI_KeypadEnter]
        && pulse.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == marker && $0.flags.contains(.maskAlphaShift) },
        "Left and Right commit it, then the Return itself, all marked as posted here")
    _ = type(kVK_ANSI_R); enter.reset()
    precondition(!enter.composing)
    print("PASS: Telegram's Return with a Hangul composition, the composition kept by its keys only")
}
#endif
