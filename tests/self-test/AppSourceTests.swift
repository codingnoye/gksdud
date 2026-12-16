import AppKit
import Carbon
import UniformTypeIdentifiers

#if TESTS
func runAppSourceTests() {
    let name = "io.gksdud.app-source-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    let rules = AppSourceRules(defaults: defaults)
    precondition(!rules.enabled && rules.rules.isEmpty)
    let blender = AppSourceRule(bundleID: "org.blenderfoundation.blender", name: "Blender", sourceID: "com.apple.keylayout.ABC")
    rules.set(blender); rules.enabled = true
    let reloaded = AppSourceRules(defaults: UserDefaults(suiteName: name)!)
    precondition(reloaded.enabled && reloaded.rules == [blender], "Rules and activation survive restart")
    var changed = blender; changed.sourceID = "com.apple.inputmethod.Korean.2SetKorean"
    rules.set(changed)
    precondition(rules.rules == [changed], "A new choice updates the app instead of adding a duplicate")
    rules.set(AppSourceRule(bundleID: "com.example.Removed", name: "Removed", sourceID: "com.example.DisabledSource"))
    precondition(rules.rules.count == 2, "Unavailable apps and input sources retain their rules")
    rules.remove(blender.bundleID)
    precondition(rules.rules.count == 1 && rules.rules[0].bundleID == "com.example.Removed")
    defaults.set(Data("bad-data".utf8), forKey: "appSources")
    precondition(rules.rules.isEmpty, "Malformed saved rules do not crash or select a source")

    var focus = AppSourceFocus()
    var first = focus.activate(101, frontmost: 101)!
    precondition(focus.accepts(first, pid: 101))
    let repeated = focus.activate(101, frontmost: 101)!
    precondition(!focus.accepts(first, pid: 101) && focus.accepts(repeated, pid: 101),
        "A reentry still applies when the intervening app's notice arrived after it lost focus")
    first = repeated
    precondition(focus.activate(102, frontmost: 101) == nil && focus.accepts(first, pid: 101), "A late notice for an app no longer focused cannot cancel the current request")
    let next = focus.activate(102, frontmost: 102)!
    precondition(!focus.accepts(first, pid: 101) && focus.accepts(next, pid: 102), "Moving even to an unregistered app invalidates the old request")
    let returned = focus.activate(101, frontmost: 101)!
    precondition(!focus.accepts(first, pid: 101) && focus.accepts(returned, pid: 101), "A -> B -> A must not revive A's first request")
    focus.cancel()
    precondition(!focus.accepts(returned, pid: 101), "Disabling or changing a rule cancels its scheduled application")
    let entered = focus.activate(101, frontmost: 101)!
    precondition(focus.activate(55, frontmost: 55, passing: true) == nil && !focus.accepts(entered, pid: 101), "Locking drops a request on its way")
    precondition(focus.activate(101, frontmost: 101) == nil, "Unlocking returns to the app without asking for its source again")
    precondition(focus.activate(101, frontmost: 101) != nil, "The next entry asks as usual")
    _ = focus.activate(55, frontmost: 101, passing: true)
    precondition(focus.activate(102, frontmost: 102) != nil, "Another app after the lock screen is a switch to it")
    var started = AppSourceFocus()
    started.begin(101)
    _ = started.activate(55, frontmost: 55, passing: true)
    precondition(started.activate(101, frontmost: 101) == nil, "Unlocked into the app that was in front before this one started")
    _ = started.activate(55, frontmost: 55, passing: true)
    precondition(started.activate(102, frontmost: 102) != nil, "The app in front was quit from the Force Quit window: the next one is a switch to it")
    var unknown = AppSourceFocus()
    _ = unknown.activate(55, frontmost: 55, passing: true)
    precondition(unknown.activate(101, frontmost: 101) != nil, "With no app known to have been in front, there is none to come back to")

    let engine = Engine(defaults: defaults, discover: { [] })
    engine.accessibilityTrusted = { true }; engine.sessionAway = { false }
    let delegate = AppDelegate(engine: engine)
    defaults.set(false, forKey: "active")
    precondition(!delegate.appSourcesActive)
    rules.enabled = true; defaults.set(true, forKey: "active")
    precondition(delegate.appSourcesActive)
    engine.paused = true; precondition(!delegate.appSourcesActive); engine.paused = false
    engine.sessionAway = { true }; precondition(!delegate.appSourcesActive); engine.sessionAway = { false }
    engine.accessibilityTrusted = { false }; precondition(!delegate.appSourcesActive); engine.accessibilityTrusted = { true }
    // A switch made by hand, or the tap going away, drops the app's source on its way.
    var waiting = delegate.appSourceFocus.activate(7, frontmost: 7)!
    delegate.rememberCapsBeforeSwitch()
    precondition(!delegate.appSourceFocus.accepts(waiting, pid: 7))
    waiting = delegate.appSourceFocus.activate(7, frontmost: 7)!
    delegate.stopKeyTap()
    precondition(!delegate.appSourceFocus.accepts(waiting, pid: 7))
    // An app's source is chosen among Korean and English, or with the sources managed, among the ones left on.
    let korean = InputSourceIdentity(id: "com.apple.inputmethod.Korean.2SetKorean", language: "ko"),
        abc = InputSourceIdentity(id: "com.apple.keylayout.ABC", language: "en"),
        japanese = InputSourceIdentity(id: "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese", language: "ja")
    delegate.sourceCache = (list: [korean, abc, japanese], layouts: [abc.id])
    precondition(delegate.appSourceChoices.map(\.id) == [korean.id, abc.id])
    defaults.set(true, forKey: "addedSources"); engine.disabledSources = [abc.id]
    precondition(delegate.appSourceChoices.map(\.id) == [korean.id, japanese.id])
    print("PASS: app source rule persistence, replacement and removal, unavailable sources, focus reentry, stale activation cancellation, the lock screen, pause/permission/session guards, the sources offered")
}
#endif
