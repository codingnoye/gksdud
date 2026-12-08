import AppKit
import Carbon
import UniformTypeIdentifiers

// Remote desktop. Parsec's host types with events parsecd posts: a modifier comes as a flags change with no key code and
// no side, so a right Command mapped nowhere on the client arrives as plain Command.

// The apps that send this Mac's keys to another machine: the ones listed, Parsec to begin with, and Universal Control,
// which is no app to pick.
struct RemoteApp: Codable, Equatable {
    var bundleID: String
    var name: String
}

struct RemoteApps {
    static let initial = [RemoteApp(bundleID: "tv.parsec.www", name: "Parsec")]
    let defaults: UserDefaults
    var list: [RemoteApp] {
        get { defaults.data(forKey: "sync.apps").flatMap { try? JSONDecoder().decode([RemoteApp].self, from: $0) } ?? Self.initial }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "sync.apps") }
    }
    func contains(_ bundleID: String) -> Bool { bundleID == universalControlID || list.contains { $0.bundleID == bundleID } }
    func add(_ app: RemoteApp) {
        list = (list.filter { $0.bundleID != app.bundleID } + [app]).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func remove(_ bundleID: String) { list = list.filter { $0.bundleID != bundleID } }
    // An app as it is listed: named as Finder shows it, which is with ".app" when Finder shows all extensions.
    static func app(at url: URL) -> RemoteApp? {
        guard let id = Bundle(url: url)?.bundleIdentifier else { return nil }
        let shown = FileManager.default.displayName(atPath: url.path)
        return RemoteApp(bundleID: id, name: shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown)
    }
    // By its path, or by the bundle ID of one installed here. A bundle that is no app, a framework or a plug-in, is
    // never in front.
    static func find(_ spec: String) -> RemoteApp? {
        guard spec.contains("/") else { return NSWorkspace.shared.urlForApplication(withBundleIdentifier: spec).flatMap(app(at:)) }
        let url = URL(fileURLWithPath: (spec as NSString).expandingTildeInPath).standardizedFileURL
        return url.pathExtension == "app" ? app(at: url) : nil
    }
    static func listable(_ bundleID: String) -> Bool { bundleID != Bundle.main.bundleIdentifier && bundleID != universalControlID }
}

// The processes whose posted keys are another machine's keyboard, each looked up once by its path. macOS has a parsecd
// of its own, which has nothing to do with Parsec.
struct RemoteSenders {
    static let names: Set<String> = ["parsecd"]
    var path: (pid_t) -> String?
    private var known: [pid_t: Bool] = [:]
    // Written out: with a private property, older compilers keep the memberwise one private.
    init(path: @escaping (pid_t) -> String? = RemoteSenders.executable) { self.path = path }
    static func executable(_ pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &path, UInt32(path.count)) > 0 ? String(cString: path) : nil
    }
    static func sends(_ path: String) -> Bool { !path.hasPrefix("/System/") && names.contains((path as NSString).lastPathComponent) }
    mutating func contains(_ pid: pid_t) -> Bool {
        if let found = known[pid] { return found }
        let found = path(pid).map(Self.sends) ?? false
        // Process IDs come around again, though not while the few seen here are remembered.
        if known.count > 64 { known.removeAll() }
        known[pid] = found
        return found
    }
}

// Command pressed and released alone by the remote keyboard is the Korean/English key. Any other key, modifier or click
// in between makes it a shortcut, and so does holding it this long.
struct LoneCommandGate {
    static let longest: TimeInterval = 0.5
    static let modifiers: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate]
    private var held: CGEventFlags = []
    private(set) var start: TimeInterval?
    // The press's time when this change ends a lone Command.
    mutating func flagsChanged(_ flags: CGEventFlags, remote: Bool, now: TimeInterval) -> TimeInterval? {
        let modifiers = flags.intersection(Self.modifiers), before = held
        held = modifiers
        if remote && before.isEmpty && modifiers == .maskCommand { start = now; return nil }
        defer { start = nil }
        guard remote, modifiers.isEmpty, before == .maskCommand, let start, now - start < Self.longest else { return nil }
        return start
    }
    mutating func interrupt() { start = nil }
}

extension AppDelegate {
    var remoteApps: RemoteApps { RemoteApps(defaults: engine.defaults) }
    // The app in front sends this Mac's keys to another machine.
    var remoteControlling: Bool { remoteFront() }
    var watchesRemoteInput: Bool { engine.remoteCommand || engine.syncMode != .off }
    // Every key, modifier and click the tap sees that this app did not post.
    func noteRemoteInput(_ event: CGEvent, type: CGEventType) {
        let pid = pid_t(event.getIntegerValueField(.eventSourceUnixProcessID))
        let posted = pid != 0 && remoteSenders.contains(pid)
        let remote = posted || pid == 0 && remoteKeyboards.sentFromOtherMac(event)
        // A key or a click on this Mac ends it. A modifier change may be the lock this app set.
        if remote {
            if !remoteControlled { remoteControlled = true; syncSessionBegan() }
        } else if pid == 0, type != .flagsChanged { remoteControlled = false }
        guard engine.remoteCommand else { loneCommand.interrupt(); return }
        guard type == .flagsChanged else { loneCommand.interrupt(); return }
        if let start = loneCommand.flagsChanged(event.flags, remote: posted, now: ProcessInfo.processInfo.systemUptime) { loneCommandReleased(since: start) }
    }
    func loneCommandReleased(since start: TimeInterval) {
        let now = ProcessInfo.processInfo.systemUptime
        // Under secure input the tap misses the keys, so Command+V looks the same as Command alone. Scrolls and drags never
        // come to the tap. A machine that says where the switch goes has it applied already.
        guard engine.active, !engine.sessionAway(), !IsSecureEventInputEnabled(), !remotePointerMoved(now - start), syncHeardAt < start - 0.3,
              let pulse = nativeSwitchPulse(keyCode: engine.target.keyCode, marker: nativePulseMarker) else { return }
        cancelLongPress()
        rememberCapsBeforeSwitch()
        switchHangul(pulse)
    }
}

// The list of remote apps, which looks like the apps of the per-app input sources.
final class RemoteAppsSettings: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    unowned let owner: AppDelegate
    let edit = NSButton(title: "원격 프로그램 목록", target: nil, action: nil)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 340), styleMask: [.titled], backing: .buffered, defer: false)
    let table = NSTableView()
    let add = NSButton(title: "+", target: nil, action: nil)
    let remove = NSButton(title: "−", target: nil, action: nil)
    private(set) var rows: [RemoteApp] = []
    private var built = false

    init(owner: AppDelegate) { self.owner = owner; super.init() }
    func build() {
        edit.target = self; edit.action = #selector(showSheet); edit.bezelStyle = .rounded
        window.title = "원격 프로그램 목록"; window.isReleasedWhenClosed = false
        let title = NSTextField(labelWithString: "원격 프로그램 목록")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("app")); column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil; table.style = .fullWidth; table.rowHeight = 32; table.intercellSpacing = .zero
        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = false; table.allowsColumnResizing = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self; table.delegate = self
        table.setAccessibilityLabel("원격 프로그램")
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let list = NSBox(); list.boxType = .custom; list.titlePosition = .noTitle
        list.cornerRadius = 7; list.borderWidth = 1; list.borderColor = .separatorColor; list.fillColor = .controlBackgroundColor
        list.contentViewMargins = .zero
        scroll.translatesAutoresizingMaskIntoConstraints = false; list.contentView!.addSubview(scroll)
        let hint = NSTextField(labelWithString: "이 앱이나 유니버설 컨트롤이 앞에 있는 동안 동기화합니다.")
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor; hint.lineBreakMode = .byTruncatingTail
        add.target = self; add.action = #selector(addApp); add.bezelStyle = .rounded; add.setAccessibilityLabel("앱 추가")
        remove.target = self; remove.action = #selector(removeApp); remove.bezelStyle = .rounded; remove.setAccessibilityLabel("선택한 앱 삭제")
        let buttons = NSStackView(views: [add, remove]); buttons.spacing = 4
        let done = NSButton(title: "완료", target: self, action: #selector(closeSheet)); done.bezelStyle = .rounded; done.keyEquivalent = "\r"
        let content = window.contentView!
        for view in [title, list, hint, buttons, done] { view.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(view) }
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
            done.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 14),
            buttons.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            buttons.centerYAnchor.constraint(equalTo: done.centerYAnchor),
            done.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            done.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            done.widthAnchor.constraint(greaterThanOrEqualToConstant: 72)
        ])
        built = true
    }
    // The list is for the mode that follows these apps.
    func refresh() {
        guard built else { return }
        let trusted = owner.engine.accessibilityTrusted()
        edit.isEnabled = trusted && owner.engine.syncMode == .remote
        add.isEnabled = trusted
        let list = owner.remoteApps.list
        if list != rows {
            let selected = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].bundleID : nil
            rows = list; table.reloadData()
            if let selected { select(selected) }
        }
        remove.isEnabled = trusted && rows.indices.contains(table.selectedRow)
    }
    private func select(_ bundleID: String) {
        guard let row = rows.firstIndex(where: { $0.bundleID == bundleID }) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false); table.scrollRowToVisible(row)
    }
    @objc func showSheet() { refresh(); owner.window.beginSheet(window) }
    @objc func closeSheet() { owner.window.endSheet(window); window.orderOut(nil) }
    @objc func addApp() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false; panel.canChooseDirectories = false; panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications"); panel.prompt = "추가"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.insert(url)
        }
    }
    func insert(_ url: URL) {
        guard let app = RemoteApps.app(at: url), RemoteApps.listable(app.bundleID) else { return }
        if !rows.contains(where: { $0.bundleID == app.bundleID }) { owner.remoteApps.add(app); refresh() }
        select(app.bundleID)
    }
    @objc func removeApp() {
        guard rows.indices.contains(table.selectedRow) else { return }
        owner.remoteApps.remove(rows[table.selectedRow].bundleID); refresh()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ notification: Notification) { remove.isEnabled = owner.engine.accessibilityTrusted() && rows.indices.contains(table.selectedRow) }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let cell = NSTableCellView()
        let name = NSTextField(labelWithString: rows[row].name); name.font = .systemFont(ofSize: 12); name.lineBreakMode = .byTruncatingTail
        name.toolTip = rows[row].bundleID
        cell.textField = name
        name.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(name)
        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 12), name.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            name.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -12)
        ])
        return cell
    }
}

#if TESTS
func runRemoteTests() {
    let command: CGEventFlags = .maskCommand, none: CGEventFlags = []
    var gate = LoneCommandGate()
    precondition(gate.flagsChanged(command, remote: true, now: 1) == nil && gate.flagsChanged(none, remote: true, now: 1.1) == 1, "Command alone switches on release")
    precondition(gate.flagsChanged(command, remote: true, now: 2) == nil && gate.flagsChanged(none, remote: true, now: 2.6) == nil, "Held, it is not a switch")
    _ = gate.flagsChanged(command, remote: true, now: 3); gate.interrupt()
    precondition(gate.flagsChanged(none, remote: true, now: 3.1) == nil, "A key or click in between makes it a shortcut")
    _ = gate.flagsChanged(command, remote: true, now: 4)
    precondition(gate.flagsChanged([.maskCommand, .maskShift], remote: true, now: 4.05) == nil && gate.flagsChanged(command, remote: true, now: 4.1) == nil
        && gate.flagsChanged(none, remote: true, now: 4.15) == nil, "Another modifier during the press")
    _ = gate.flagsChanged(.maskShift, remote: true, now: 5)
    precondition(gate.flagsChanged([.maskCommand, .maskShift], remote: true, now: 5.05) == nil && gate.flagsChanged(command, remote: true, now: 5.1) == nil
        && gate.flagsChanged(none, remote: true, now: 5.15) == nil, "Command pressed under another modifier")
    precondition(gate.flagsChanged(command, remote: false, now: 6) == nil && gate.flagsChanged(none, remote: false, now: 6.1) == nil, "This Mac's own Command is left alone")
    precondition(gate.flagsChanged(command, remote: true, now: 7) == nil && gate.flagsChanged(none, remote: false, now: 7.1) == nil, "Released by another keyboard")
    precondition(gate.flagsChanged([.maskCommand, .maskAlphaShift], remote: true, now: 8) == nil
        && gate.flagsChanged(.maskAlphaShift, remote: true, now: 8.1) == 8, "Caps Lock on does not count as a modifier")
    precondition(gate.flagsChanged(.maskAlternate, remote: true, now: 9) == nil && gate.flagsChanged(none, remote: true, now: 9.1) == nil, "Only Command")

    var looked = 0
    var senders = RemoteSenders(path: { pid in
        looked += 1
        return [7: "/Applications/Parsec.app/Contents/MacOS/parsecd", 8: "/Applications/Hammerspoon.app/Contents/MacOS/Hammerspoon",
                10: "/System/Library/PrivateFrameworks/CoreParsec.framework/parsecd"][pid]
    })
    precondition(senders.contains(7) && senders.contains(7) && !senders.contains(8) && !senders.contains(9) && !senders.contains(10) && looked == 4,
                 "Each process is looked up once, and macOS's own parsecd is not Parsec's")

    let name = "io.gksdud.remote-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    let engine = Engine(defaults: defaults, discover: { [] })
    engine.accessibilityTrusted = { true }; engine.sessionAway = { false }
    let delegate = AppDelegate(engine: engine)
    precondition(!delegate.watchesRemoteInput && !engine.remoteCommand && engine.syncMode == .off, "Off until chosen")
    defaults.set(true, forKey: "remoteCommand"); precondition(delegate.watchesRemoteInput)
    defaults.set(false, forKey: "remoteCommand"); defaults.set("always", forKey: "sync"); precondition(delegate.watchesRemoteInput && engine.syncMode == .always)
    defaults.set("nonsense", forKey: "sync"); precondition(engine.syncMode == .off)
    // Input the HID system reports as its own, from a service the kernel has, is this Mac's keyboard.
    delegate.remoteSenders = RemoteSenders(path: { $0 == 7 ? "/Applications/Parsec.app/Contents/MacOS/parsecd" : nil })
    delegate.remoteKeyboards.inKernel = { _ in true }
    func key(pid: Int64) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
        event.setIntegerValueField(.eventSourceUnixProcessID, value: pid); return event
    }
    delegate.noteRemoteInput(key(pid: 7), type: .keyDown); precondition(delegate.remoteControlled, "Keys parsecd posts are another machine's")
    delegate.noteRemoteInput(key(pid: 8), type: .keyDown); precondition(delegate.remoteControlled, "Another app's posted key says nothing of who is typing")
    delegate.noteRemoteInput(key(pid: 0), type: .flagsChanged); precondition(delegate.remoteControlled, "A lock set by software changes the modifiers too")
    delegate.noteRemoteInput(key(pid: 0), type: .keyDown); precondition(!delegate.remoteControlled, "This Mac's keyboard ends it")

    // The apps this Mac types on another machine with.
    let apps = delegate.remoteApps, parsec = RemoteApps.initial[0]
    var front: String? = parsec.bundleID
    delegate.frontBundleID = { front }
    precondition(apps.list == [parsec] && delegate.remoteControlling, "Parsec is listed until the list is changed")
    front = universalControlID; precondition(delegate.remoteControlling, "Universal Control needs no listing")
    front = "com.example.Remote"; precondition(!delegate.remoteControlling)
    front = nil; precondition(!delegate.remoteControlling)
    let other = RemoteApp(bundleID: "com.example.Remote", name: "Another")
    apps.add(other); apps.add(other)
    front = other.bundleID
    precondition(apps.list == [other, parsec] && delegate.remoteControlling, "Sorted by name, each app once")
    precondition(RemoteApps(defaults: UserDefaults(suiteName: name)!).list == [other, parsec], "The list survives restart")
    apps.remove(parsec.bundleID); front = parsec.bundleID
    precondition(apps.list == [other] && !delegate.remoteControlling, "An app taken off the list is an app like any other")
    apps.remove(other.bundleID); front = universalControlID
    precondition(apps.list.isEmpty && delegate.remoteControlling, "An emptied list stays empty")
    defaults.set(Data("bad-data".utf8), forKey: "sync.apps"); precondition(apps.list == [parsec])
    print("PASS: lone Command press, hold, interruption and other modifiers, remote senders looked up once, remote input noticed and ended, remote apps listed")
}
#endif
