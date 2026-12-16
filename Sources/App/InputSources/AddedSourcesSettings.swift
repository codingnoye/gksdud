import AppKit

// Moves `id` to `index` among the cycle's visible members, keeping the others (turned off, or gone) in their places.
func movedCycle(_ order: [String], visible: [String], moving id: String, to index: Int) -> [String] {
    guard let from = visible.firstIndex(of: id) else { return order }
    var moved = visible
    moved.remove(at: from)
    moved.insert(id, at: min(max(0, from < index ? index - 1 : index), moved.count))
    var slots = moved.makeIterator()
    return order.map { visible.contains($0) ? slots.next() ?? $0 : $0 }
}

private final class SourceCheckbox: NSButton { var sourceID = "" }
private final class SourceKeyPicker: NSPopUpButton { var sourceID = "" }
private final class InternalKeyPicker: NSPopUpButton { var sourceID = "" }
// Only the cycle's rows start a drag; the table would otherwise hide a row it has nothing to drag for.
final class SourceTable: NSTableView {
    var draggable: (Int) -> Bool = { _ in false }
    override func canDragRows(with rowIndexes: IndexSet, at mouseDownPoint: NSPoint) -> Bool {
        rowIndexes.allSatisfy(draggable) && super.canDragRows(with: rowIndexes, at: mouseDownPoint)
    }
}

// The 입력 소스 추가 section of the extras tab, and its sheet: each source in use or not, in the cycle or not, and its key.
final class AddedSourcesSettings: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private static let rowType = NSPasteboard.PasteboardType("io.gksdud.cycle-source")
    unowned let owner: AppDelegate
    private var engine: Engine { owner.engine }
    let enable = NSButton(checkboxWithTitle: "활성화", target: nil, action: nil)
    let edit = NSButton(title: "입력 소스 설정", target: nil, action: nil)
    let warning = NSTextField(wrappingLabelWithString: "")
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 490), styleMask: [.titled], backing: .buffered, defer: false)
    let table = SourceTable()
    let returns = NSButton(checkboxWithTitle: "전용 전환 키를 한 번 더 누를 시 직전 입력 소스로 전환", target: nil, action: nil)
    let compatible = NSButton(checkboxWithTitle: "호환성 모드", target: nil, action: nil)
    let sheetWarning = NSTextField(wrappingLabelWithString: "")
    enum Group { case cycle, other, off }
    // A source, or the gap between two groups.
    enum Row: Equatable { case source(String, Group), gap }
    private(set) var rows: [Row] = []
    private var identities: [String: InputSourceIdentity] = [:], titles: [String: String] = [:]
    // English rows without an icon of their own show the English icon, which follows its case.
    private var englishIcons: [NSImageView] = []
    private var signature = ""
    private var error: String?
    private var usable = false

    init(owner: AppDelegate) { self.owner = owner; super.init() }

    func install(in panel: NSStackView) {
        enable.target = self; enable.action = #selector(toggle)
        edit.target = self; edit.action = #selector(showSheet); edit.bezelStyle = .rounded
        warning.font = .systemFont(ofSize: 11); warning.textColor = .systemOrange
        let section = NSStackView(views: [enable, edit, warning]); section.orientation = .vertical; section.alignment = .leading; section.spacing = 8
        section.setCustomSpacing(10, after: enable)
        warning.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        panel.addArrangedSubview(section)
        section.widthAnchor.constraint(equalTo: panel.widthAnchor).isActive = true
        buildSheet()
        refresh(force: true)
    }
    private func buildSheet() {
        window.title = "입력 소스 설정"
        window.isReleasedWhenClosed = false
        let content = window.contentView!
        let title = NSTextField(labelWithString: "입력 소스 설정")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        func hint(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text); label.font = .systemFont(ofSize: 11); label.textColor = .secondaryLabelColor
            return label
        }
        let dragHint = hint("드래그로 순환 순서를 변경할 수 있어요.")
        for (id, name, width) in [("name", "입력 소스", 0.0), ("enabled", "활성화", 60.0), ("cycle", "한영 키로 순환", 100.0), ("key", "전용 전환 키", 170.0), ("internal", "내부 키", 110.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = name
            if width > 0 {
                column.width = width; column.minWidth = width; column.maxWidth = width
                column.headerCell.alignment = .center
            } else { column.resizingMask = .autoresizingMask }
            table.addTableColumn(column)
        }
        table.style = .fullWidth
        table.rowHeight = 34
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.allowsColumnReordering = false
        table.allowsColumnResizing = false
        table.dataSource = self; table.delegate = self
        table.draggable = { [unowned self] row in
            guard self.usable, self.rows.indices.contains(row), case .source(_, .cycle) = self.rows[row] else { return false }
            return true
        }
        table.registerForDraggedTypes([Self.rowType])
        table.draggingDestinationFeedbackStyle = .gap
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.setAccessibilityLabel("입력 소스")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = table
        let list = NSBox()
        list.boxType = .custom; list.titlePosition = .noTitle
        list.cornerRadius = 7; list.borderWidth = 1
        list.borderColor = .separatorColor; list.fillColor = .controlBackgroundColor
        list.contentViewMargins = .zero
        scroll.translatesAutoresizingMaskIntoConstraints = false
        list.contentView!.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: list.contentView!.leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: list.contentView!.trailingAnchor, constant: -1),
            scroll.topAnchor.constraint(equalTo: list.contentView!.topAnchor, constant: 1),
            scroll.bottomAnchor.constraint(equalTo: list.contentView!.bottomAnchor, constant: -1)
        ])
        returns.target = self; returns.action = #selector(toggleReturns)
        compatible.target = self; compatible.action = #selector(toggleCompatible)
        let compatibleHint = hint("WeChat 입력기 등 서드파티 입력기 사용 중 전환이 다른 입력 소스로 가면 켜주세요.")
        sheetWarning.font = .systemFont(ofSize: 11); sheetWarning.textColor = .systemOrange
        let compatibleRow = NSStackView(views: [compatible, compatibleHint])
        compatibleRow.orientation = .vertical; compatibleRow.alignment = .leading; compatibleRow.spacing = 2
        let options = NSStackView(views: [returns, compatibleRow, sheetWarning])
        options.orientation = .vertical; options.alignment = .leading; options.spacing = 8
        let done = NSButton(title: "완료", target: self, action: #selector(closeSheet))
        done.bezelStyle = .rounded; done.keyEquivalent = "\r"
        for view in [title, dragHint, list, options, done] { view.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(view) }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            dragHint.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            dragHint.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            compatibleHint.leadingAnchor.constraint(equalTo: compatible.leadingAnchor, constant: 20),
            list.topAnchor.constraint(equalTo: dragHint.bottomAnchor, constant: 12),
            list.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            options.topAnchor.constraint(equalTo: list.bottomAnchor, constant: 14),
            options.leadingAnchor.constraint(equalTo: list.leadingAnchor, constant: 2),
            options.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            sheetWarning.widthAnchor.constraint(equalTo: options.widthAnchor),
            done.topAnchor.constraint(equalTo: options.bottomAnchor, constant: 16),
            done.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            done.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            done.widthAnchor.constraint(greaterThanOrEqualToConstant: 72)
        ])
    }
    @objc func showSheet() {
        refresh(force: true)
        guard let parent = owner.window, window.sheetParent == nil else { return }
        parent.beginSheet(window)
    }
    @objc private func closeSheet() { window.sheetParent?.endSheet(window); window.orderOut(nil) }
    // Shown until the next switch succeeds; typing focus stays where it is.
    func showError(_ message: String?) {
        guard error != message else { return }
        error = message; refresh(force: true)
    }
    // Repair calls this every second, so the rows are rebuilt only when something they show changed.
    func refresh(force: Bool = false) {
        guard force || owner.window?.isVisible == true else { return }
        let trusted = engine.accessibilityTrusted(), on = engine.addedSourcesEnabled, groups = owner.sourceGroups()
        // Built in steps: as one literal it exceeds the type-checker time limit on older Swift (macos-15 CI).
        var parts: [String] = [String(trusted), String(on), owner.cycleOrder.joined(separator: ","), engine.disabledSources.sorted().joined(separator: ",")]
        parts += [engine.sourceKeys.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ","), String(engine.sourceKeyReturns)]
        parts += [owner.enabledSources().map(\.id).joined(separator: ","), engine.defaultSources.map(String.init).joined(separator: ",")]
        parts += [engine.keyboards.result.blockedTargets.sorted().map(String.init).joined(separator: ","), String(owner.iconStyle), error ?? ""]
        parts += [String(engine.addedSourcesCompatible), String(engine.target.keyCode)]
        parts += [engine.internalKeys().sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.target.name)\($0.value.automatic)" }.joined(separator: ",")]
        let state = parts.joined(separator: "|")
        guard force || state != signature else { return }
        signature = state
        enable.state = on ? .on : .off
        enable.isEnabled = trusted
        enable.toolTip = trusted ? nil : accessibilityHint
        usable = trusted && on
        edit.isEnabled = usable
        returns.state = engine.sourceKeyReturns ? .on : .off
        compatible.state = engine.addedSourcesCompatible ? .on : .off
        for control in [returns, compatible] { control.isEnabled = usable }
        identities = Dictionary(owner.enabledSources().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var next: [Row] = []
        for (group, ids) in [(Group.cycle, groups.cycle.map(\.id)), (.other, groups.other.map(\.id)), (.off, groups.off.map(\.id))] where !ids.isEmpty {
            if !next.isEmpty { next.append(.gap) }
            next += ids.map { .source($0, group) }
        }
        rows = next
        titles = Dictionary(next.compactMap { row -> (String, String)? in
            if case .source(let id, _) = row { return (id, AppDelegate.sourceTitle(id)) }; return nil
        }, uniquingKeysWith: { first, _ in first })
        englishIcons = []
        table.reloadData()
        // An app's source is chosen among the ones in use here.
        owner.appSourcesSettings.refresh(force: force)
        owner.syncSettings.refresh(force: force)
        // Only states the user has to act on.
        let text = !usable ? "" : error ?? currentWarning()
        for label in [warning, sheetWarning] { label.stringValue = text; label.isHidden = text.isEmpty }
    }
    private func currentWarning() -> String {
        if !engine.sourceKeysAmongHangulKeys().isEmpty { return "전용 전환 키가 한영 키와 겹칩니다. 다른 키를 선택해주세요." }
        if let blocked = engine.sourceKeyTargets.values.sorted(by: { $0.keyCode < $1.keyCode })
            .first(where: { engine.keyboards.result.blockedTargets.contains($0.usage) }) {
            return "\(blocked.name)이 다른 키 매핑에서 사용 중이라 전용 전환 키를 적용하지 못했습니다."
        }
        return ""
    }
    func showEnglishIcon(_ image: NSImage) {
        for icon in englishIcons where icon.image !== image { icon.image = image }
    }
    var cycleCount: Int { rows.filter { if case .source(_, .cycle) = $0 { return true }; return false }.count }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows[row] == .gap ? 9 : tableView.rowHeight }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard case .source(let id, let group) = rows[row], let column = tableColumn?.identifier.rawValue else {
            guard tableColumn === tableView.tableColumns.first else { return nil }
            let line = NSBox(); line.boxType = .separator
            let cell = NSView(); line.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(line)
            NSLayoutConstraint.activate([line.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                                         line.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 12),
                                         line.widthAnchor.constraint(equalToConstant: tableView.bounds.width - 24)])
            return cell
        }
        let source = identities[id], name = titles[id] ?? id
        let live = usable && group != .off
        let cell = NSView()
        func center(_ view: NSView) -> NSView {
            view.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(view)
            NSLayoutConstraint.activate([view.centerXAnchor.constraint(equalTo: cell.centerXAnchor), view.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        }
        // Turned off, only its checkbox shows, so the row reads as one to turn back on; its other settings wait.
        if group == .off && column != "enabled" && column != "name" { return cell }
        switch column {
        case "enabled":
            let box = SourceCheckbox(checkboxWithTitle: "", target: self, action: #selector(toggleSource(_:)))
            box.sourceID = id; box.state = group == .off ? .off : .on
            box.isEnabled = usable; box.setAccessibilityLabel("\(name) 활성화")
            return center(box)
        case "cycle":
            let box = SourceCheckbox(checkboxWithTitle: "", target: self, action: #selector(toggleCycle(_:)))
            box.sourceID = id; box.state = owner.cycleOrder.contains(id) ? .on : .off
            box.isEnabled = live; box.setAccessibilityLabel("\(name) 한영 키로 순환")
            return center(box)
        case "internal":
            // The F-key a single key goes to; a Space combination is caught as it is.
            let picker = InternalKeyPicker(frame: .zero, pullsDown: false)
            picker.sourceID = id; picker.controlSize = .small; picker.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            picker.autoenablesItems = false
            if let assigned = engine.internalKey(for: id), let key = engine.usedSourceKeys[id] {
                let automatic = engine.internalKeys(ignoring: id)[key]?.target ?? assigned.target
                picker.addItem(withTitle: "\(automatic.name) (자동)")
                picker.menu?.addItem(.separator())
                for target in targets {
                    picker.addItem(withTitle: target.name); picker.lastItem?.representedObject = target.name
                    // The Korean/English key's own.
                    picker.lastItem?.isEnabled = target.name != engine.target.name
                }
                if assigned.automatic { picker.selectItem(at: 0) } else { picker.selectItem(withTitle: assigned.target.name) }
                picker.isEnabled = live
            } else {
                picker.addItem(withTitle: "—"); picker.isEnabled = false
            }
            picker.target = self; picker.action = #selector(changeInternalKey(_:))
            picker.setAccessibilityLabel("\(name) 내부 키")
            picker.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(picker)
            NSLayoutConstraint.activate([picker.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                                         picker.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                                         picker.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12)])
            return cell
        case "key":
            let picker = SourceKeyPicker(frame: .zero, pullsDown: false)
            picker.sourceID = id; picker.controlSize = .small; picker.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            picker.addItem(withTitle: "없음")
            for key in hangulKeys {
                if key == spaceCombos.first { picker.menu?.addItem(.separator()) }
                picker.addItem(withTitle: sourceName(key)); picker.lastItem?.representedObject = NSNumber(value: key)
            }
            if let key = engine.sourceKeys[id] { picker.selectItem(withTitle: sourceName(key)) } else { picker.selectItem(at: 0) }
            picker.target = self; picker.action = #selector(changeKey(_:))
            picker.isEnabled = live
            picker.setAccessibilityLabel("\(name) 전용 전환 키")
            picker.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(picker)
            NSLayoutConstraint.activate([picker.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                                         picker.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                                         picker.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12)])
            return cell
        default:
            let native = owner.cachedNativeIcon(id)
            let icon = NSImageView(image: native ?? source.map(owner.sourceIcon) ?? owner.badgeImage(label: "", filled: false))
            if native == nil, source.map(isEnglish) == true { englishIcons.append(icon) }
            if icon.image?.isTemplate == true { icon.contentTintColor = live ? .labelColor : .disabledControlTextColor }
            icon.alphaValue = live || icon.image?.isTemplate == true ? 1 : 0.4
            let label = NSTextField(labelWithString: name)
            label.lineBreakMode = .byTruncatingTail; label.textColor = live ? .labelColor : .disabledControlTextColor
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.toolTip = name
            var views: [NSView] = [icon, label]
            // Only the cycle's order is dragged.
            if group == .cycle {
                let handle = NSImageView(image: NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: "순서 변경")!)
                handle.contentTintColor = live ? .tertiaryLabelColor : .quaternaryLabelColor
                views.insert(handle, at: 0)
            } else { views.insert(NSView(frame: NSRect(x: 0, y: 0, width: 16, height: 1)), at: 0) }
            let stack = NSStackView(views: views); stack.spacing = 8; stack.alignment = .centerY
            views[0].widthAnchor.constraint(equalToConstant: 16).isActive = true
            icon.widthAnchor.constraint(equalToConstant: 22).isActive = true; icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
            stack.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(stack)
            NSLayoutConstraint.activate([stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                                         stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
                                         stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -8)])
            return cell
        }
    }
    // Drags the cycle's rows within the cycle.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard usable, case .source(let id, .cycle) = rows[row] else { return nil }
        let item = NSPasteboardItem(); item.setString(id, forType: Self.rowType)
        return item
    }
    // Below the cycle, a row goes to its end.
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingPasteboard.string(forType: Self.rowType) != nil else { return [] }
        if row > cycleCount || dropOperation != .above { tableView.setDropRow(min(row, cycleCount), dropOperation: .above) }
        return .move
    }
    // A drag dropped nowhere shows its rows again.
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation == [] { tableView.reloadData() }
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let id = info.draggingPasteboard.string(forType: Self.rowType) else { return false }
        moveCycle(id, to: row)
        return true
    }
    func moveCycle(_ id: String, to index: Int) {
        let visible = rows.compactMap { row -> String? in if case .source(let id, .cycle) = row { return id }; return nil }
        setCycle(movedCycle(owner.cycleOrder, visible: visible, moving: id, to: index))
    }

    private func save(_ change: () -> Void) { change(); owner.addedSourcesChanged() }
    @objc func toggleCompatible() { save { engine.defaults.set(compatible.state == .on, forKey: "addedSourcesCompatibility") } }
    @objc func toggleReturns() { save { engine.defaults.set(returns.state == .on, forKey: "sourceKeyReturns") } }
    @objc func toggle() {
        if enable.state == .on {
            // The keys take keys away from the keyboard, so the same warnings as choosing them apply.
            let disabled = engine.disabledSources, available = engine.availableSources()
            for key in engine.sourceKeys.filter({ !disabled.contains($0.key) && available?.contains($0.key) != false }).values.sorted()
            where !confirmKey(key) { refresh(force: true); return }
        }
        save { engine.defaults.set(enable.state == .on, forKey: "addedSources") }
    }
    // The whole cycle at once, from the command line or a drag.
    func setCycle(_ order: [String]) { save { engine.cycleSources = order } }
    @objc private func toggleCycle(_ sender: SourceCheckbox) { setCycle(id: sender.sourceID, sender.state == .on) }
    func setCycle(id: String, _ on: Bool) {
        var order = owner.cycleOrder
        order.removeAll { $0 == id }
        if on { order.append(id) }
        setCycle(order)
    }
    @objc private func toggleSource(_ sender: SourceCheckbox) {
        guard setSource(sender.sourceID, on: sender.state == .on) else { refresh(force: true); return }
    }
    // A source turned back on takes its key back, with the same warnings. False keeps it off.
    @discardableResult func setSource(_ id: String, on: Bool) -> Bool {
        if on, let key = engine.sourceKeys[id], !engine.usedSourceKeys.values.contains(key), !confirmKey(key) { return false }
        save { if on { engine.disabledSources.remove(id) } else { engine.disabledSources.insert(id) } }
        return true
    }
    @objc private func changeInternalKey(_ sender: InternalKeyPicker) {
        setInternalKey(sender.selectedItem?.representedObject as? String, for: sender.sourceID)
    }
    // nil goes back to automatic.
    func setInternalKey(_ name: String?, for id: String) { save { engine.setInternalKey(name, for: id) } }
    @objc private func changeKey(_ sender: SourceKeyPicker) {
        let key = (sender.selectedItem?.representedObject as? NSNumber)?.uint64Value
        if !setKey(key, for: sender.sourceID) { refresh(force: true) }
    }
    // False when the key stays as it was.
    @discardableResult func setKey(_ key: UInt64?, for id: String) -> Bool {
        guard let key else { save { engine.setSourceKey(nil, for: id) }; return true }
        guard engine.sourceKeys[id] != key else { return true }
        guard !(engine.defaultSources.contains(key) || engine.keyboards.maps(key, default: engine.defaultSources)) else {
            let alert = NSAlert(); alert.messageText = "\(sourceName(key))은 한영 키로 사용 중입니다."
            alert.informativeText = "다른 키를 선택해주세요."
            _ = owner.runAlert(alert); return false
        }
        // Moved from another source, it was confirmed there.
        guard engine.usedSourceKeys.values.contains(key) || confirmKey(key) else { return false }
        save { engine.setSourceKey(key, for: id) }
        return true
    }
    // Caps Lock stops being Caps Lock, a system shortcut on the same Space combination stops working, and another app's
    // mapping of the key is replaced. False keeps the old key.
    private func confirmKey(_ key: UInt64) -> Bool {
        guard owner.confirmCapsLockKey(key == sources[2], as: "전용 전환 키") else { return false }
        if engine.systemShortcutUses(key) {
            let alert = NSAlert(); alert.messageText = "\(sourceName(key))은 시스템 단축키에서 사용 중입니다."
            alert.informativeText = "전용 전환 키로 쓰면 그 단축키는 동작하지 않습니다."
            alert.addButton(withTitle: "변경"); alert.addButton(withTitle: "취소")
            guard owner.runAlert(alert) == .alertFirstButtonReturn else { return false }
        }
        guard sources.contains(key), engine.sourceKeyConflict(key) else { return true }
        let alert = NSAlert(); alert.messageText = "\(sourceName(key))에 다른 매핑이 있습니다."
        alert.informativeText = "선택한 키를 입력 소스 전환 전용으로 바꿉니다. 다른 앱에서도 이 키의 재매핑을 꺼주세요. 기존 매핑은 해제 시 복원됩니다."
        alert.addButton(withTitle: "변경"); alert.addButton(withTitle: "취소")
        return owner.runAlert(alert) == .alertFirstButtonReturn
    }
}
