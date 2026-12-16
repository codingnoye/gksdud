import AppKit

final class SyncSettings: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    // `connect`: a machine on the tailnet with its list open, to be asked with a click. `accept`: one that asks here.
    enum Action { case none, connect, accept }
    // Without a button to press: `waiting` for the other machine to accept, `settling` until it is heard with the key, `paired`.
    enum Stage { case paired, waiting, settling }
    struct Row: Equatable {
        var id: String; var title: String; var detail: String; var heard: Bool; var action = Action.none; var listed = true; var stage = Stage.paired
    }
    unowned let owner: AppDelegate
    let mode = NSPopUpButton()
    let edit = NSButton(title: "기기 설정", target: nil, action: nil)
    let error = NSTextField(labelWithString: "")
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 348), styleMask: [.titled], backing: .buffered, defer: false)
    let notice = NSTextField(labelWithString: "")
    let table = NSTableView()
    let remove = NSButton(title: "−", target: nil, action: nil)
    private(set) var rows: [Row] = []
    private var installed = false

    init(owner: AppDelegate) { self.owner = owner; super.init() }
    func install(in panel: NSStackView) {
        mode.addItems(withTitles: SyncMode.allCases.map(\.title)); mode.target = self; mode.action = #selector(changeMode)
        mode.setAccessibilityLabel("Tailscale로 동기화")
        edit.target = self; edit.action = #selector(showSheet); edit.bezelStyle = .rounded
        owner.remoteAppsSettings.build()
        let row = NSStackView(views: [mode, edit, owner.remoteAppsSettings.edit]); row.spacing = 8; row.alignment = .centerY
        error.font = .systemFont(ofSize: 11); error.textColor = .systemOrange; error.isHidden = true
        let section = NSStackView(views: [row, error]); section.orientation = .vertical; section.alignment = .leading; section.spacing = 6
        panel.addArrangedSubview(section)
        buildSheet(); installed = true; refresh(force: true)
    }
    private func buildSheet() {
        window.title = "기기 설정"; window.isReleasedWhenClosed = false
        let title = NSTextField(labelWithString: "기기 설정")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        notice.font = .systemFont(ofSize: 11); notice.textColor = .systemOrange; notice.lineBreakMode = .byTruncatingTail
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("device")); column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil; table.style = .fullWidth; table.rowHeight = 32; table.intercellSpacing = .zero
        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = false; table.allowsColumnResizing = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self; table.delegate = self
        table.setAccessibilityLabel("기기")
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let list = NSBox(); list.boxType = .custom; list.titlePosition = .noTitle
        list.cornerRadius = 7; list.borderWidth = 1; list.borderColor = .separatorColor; list.fillColor = .controlBackgroundColor
        list.contentViewMargins = .zero
        scroll.translatesAutoresizingMaskIntoConstraints = false; list.contentView!.addSubview(scroll)
        let hint = NSTextField(labelWithString: "Tailscale 내의 다른 장치에서도 이 창을 열어 페어링합니다.")
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor; hint.lineBreakMode = .byTruncatingTail
        remove.target = self; remove.action = #selector(removeDevice); remove.bezelStyle = .rounded; remove.setAccessibilityLabel("선택한 기기 삭제")
        let done = NSButton(title: "완료", target: self, action: #selector(closeSheet)); done.bezelStyle = .rounded; done.keyEquivalent = "\r"
        let content = window.contentView!
        for view in [title, notice, list, hint, remove, done] { view.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(view) }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: list.contentView!.leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: list.contentView!.trailingAnchor, constant: -1),
            scroll.topAnchor.constraint(equalTo: list.contentView!.topAnchor, constant: 1),
            scroll.bottomAnchor.constraint(equalTo: list.contentView!.bottomAnchor, constant: -1),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            list.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 14),
            list.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            hint.topAnchor.constraint(equalTo: list.bottomAnchor, constant: 6),
            hint.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            notice.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 4),
            notice.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            notice.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            notice.heightAnchor.constraint(equalToConstant: 14),
            done.topAnchor.constraint(equalTo: notice.bottomAnchor, constant: 10),
            remove.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            remove.centerYAnchor.constraint(equalTo: done.centerYAnchor),
            done.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            done.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            done.widthAnchor.constraint(greaterThanOrEqualToConstant: 72)
        ])
    }
    // The machines connected here, gray when not heard from, then the ones that ask to be connected, the ones accepted
    // here and not heard with the key yet, the ones asked from here and not yet accepted there, and the ones found on
    // the tailnet.
    func deviceRows() -> [Row] {
        let sync = owner.sync, devices = sync.devices
        // One connected that asks again, as after it dropped the key unheard, can still be taken off.
        let paired = Set(sync.store.peers.map(\.id))
        var list = sync.store.peers.filter { sync.joining[$0.id] == nil && sync.asking[$0.id] == nil && sync.settling[$0.id] == nil }.map { peer -> Row in
            let device = devices[peer.id]
            return Row(id: peer.id, title: peer.name, detail: device.map { SyncLink.text($0.address) } ?? "", heard: device != nil,
                       action: device == nil && sync.found[peer.id] != nil ? .connect : .none)
        }
        list += sync.asking.sorted { ($0.value.message.name, $0.key) < ($1.value.message.name, $1.key) }.map {
            Row(id: $0.key, title: $0.value.message.name, detail: "", heard: true, action: .accept, listed: paired.contains($0.key))
        }
        list += sync.settling.filter { sync.asking[$0.key] == nil }.sorted { $0.key < $1.key }.map {
            Row(id: $0.key, title: $0.value.name, detail: "", heard: false, stage: .settling)
        }
        list += sync.joining.filter { sync.asking[$0.key] == nil && sync.settling[$0.key] == nil }.sorted { $0.key < $1.key }.map {
            Row(id: $0.key, title: $0.value.name, detail: "", heard: false, stage: .waiting)
        }
        let others = sync.found.filter { entry in !list.contains { $0.id == entry.key } }
        list += others.sorted { ($0.value.offer.name, $0.key) < ($1.value.offer.name, $1.key) }.map {
            Row(id: $0.key, title: $0.value.offer.name, detail: "", heard: true, action: .connect, listed: false)
        }
        return list
    }
    // Repair calls this every second; a hidden window catches up within a second of being shown.
    func refresh(force: Bool = false) {
        guard installed, force || owner.window?.isVisible == true else { return }
        let trusted = owner.engine.accessibilityTrusted(), current = owner.engine.syncMode
        mode.selectItem(at: SyncMode.allCases.firstIndex(of: current) ?? 0); mode.isEnabled = trusted
        edit.isEnabled = trusted && current != .off
        owner.remoteAppsSettings.refresh()
        let message = owner.sync.failed ? "동기화 포트를 열지 못했습니다." : ""
        if error.stringValue != message { error.stringValue = message; error.isHidden = message.isEmpty }
        guard force || window.isVisible else { return }
        if let name = owner.sync.takeUnanswered() { notice.stringValue = "\(name)에 연결하지 못했습니다." }
        let list = deviceRows()
        if list != rows {
            let selected = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].id : nil
            rows = list; table.reloadData()
            if let selected, let row = rows.firstIndex(where: { $0.id == selected }) { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        }
        remove.isEnabled = rows.indices.contains(table.selectedRow) && rows[table.selectedRow].listed
    }
    @objc func changeMode() {
        guard SyncMode.allCases.indices.contains(mode.indexOfSelectedItem) else { return }
        owner.engine.defaults.set(SyncMode.allCases[mode.indexOfSelectedItem].rawValue, forKey: "sync")
        owner.sync.update(); refresh(force: true)
    }
    // While the list is open, this machine can be found and asked, and finds the others.
    @objc func showSheet() {
        notice.stringValue = ""
        owner.sync.listOpen = true; owner.sync.update()
        refresh(force: true); owner.window.beginSheet(window)
    }
    @objc func closeSheet() {
        owner.sync.listOpen = false
        owner.window.endSheet(window); window.orderOut(nil)
    }
    // A row's button: a machine found is asked, one that asks is accepted.
    @objc func act(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        let row = rows[sender.tag]
        notice.stringValue = ""
        if row.action == .accept ? owner.sync.accept(row.id) : owner.sync.connect(row.id) { show(row.id) }
    }
    private func show(_ id: String) {
        refresh(force: true)
        if let row = rows.firstIndex(where: { $0.id == id }) { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false); table.scrollRowToVisible(row) }
    }
    @objc func removeDevice() {
        guard rows.indices.contains(table.selectedRow), rows[table.selectedRow].listed else { return }
        owner.sync.remove(rows[table.selectedRow].id); refresh(force: true)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ notification: Notification) { remove.isEnabled = rows.indices.contains(table.selectedRow) && rows[table.selectedRow].listed }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let entry = rows[row], cell = NSTableCellView()
        let name = NSTextField(labelWithString: entry.title); name.font = .systemFont(ofSize: 12); name.lineBreakMode = .byTruncatingTail
        name.textColor = entry.heard ? .labelColor : .secondaryLabelColor
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.textField = name
        func small(_ title: String) -> NSButton {
            let button = NSButton(title: title, target: nil, action: nil)
            button.bezelStyle = .rounded; button.controlSize = .small; button.font = .systemFont(ofSize: 11); button.lineBreakMode = .byTruncatingTail
            button.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            return button
        }
        func spinner() -> NSView {
            let spinner = NSProgressIndicator(); spinner.style = .spinning; spinner.controlSize = .small; spinner.isIndeterminate = true
            spinner.startAnimation(nil); spinner.setAccessibilityElement(false)
            return spinner
        }
        let trailing: NSView
        if entry.action != .none {
            let title = entry.action == .accept ? "페어링 수락" : "페어링"
            let button = small(title); button.target = self; button.action = #selector(act(_:)); button.tag = row
            button.setAccessibilityLabel("\(entry.title) \(title)")
            // One that asks is waiting on this click.
            if entry.action == .accept {
                let stack = NSStackView(views: [spinner(), button]); stack.spacing = 6; stack.alignment = .centerY
                trailing = stack
            } else { trailing = button }
        } else {
            // What stage the pairing is at, as a button that cannot be pressed: a spinner while it waits, a green check when done.
            let mark: NSView
            if entry.stage == .paired {
                let check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil) ?? NSImage())
                check.contentTintColor = .systemGreen; check.symbolConfiguration = .init(pointSize: 13, weight: .regular)
                mark = check
            } else { mark = spinner() }
            let title = entry.stage == .paired ? "페어링됨" : entry.stage == .waiting ? "\(entry.title)에서 수락 필요" : "페어링 중"
            let state = small(title); state.isEnabled = false
            let detail = NSTextField(labelWithString: entry.detail); detail.font = .systemFont(ofSize: 11); detail.textColor = .secondaryLabelColor
            detail.lineBreakMode = .byTruncatingTail; detail.isHidden = entry.detail.isEmpty
            let stack = NSStackView(views: [detail, mark, state]); stack.spacing = 6; stack.alignment = .centerY
            stack.setCustomSpacing(10, after: detail)
            trailing = stack
        }
        for view in [name, trailing] { view.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(view) }
        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 12), name.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            name.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
            name.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -16),
            trailing.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12), trailing.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}
