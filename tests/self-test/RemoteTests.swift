import AppKit
import Carbon
import UniformTypeIdentifiers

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
